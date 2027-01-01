import Cocoa

extension ToolbarView {
    private func applyCardStyle(to view: NSView) {
        WeSnapTheme.applyFloatingCardStyle(to: view)
    }

    func setupMainBar() {
        applyCardStyle(to: mainBar)
        mainBar.setAccessibilityIdentifier("toolbar.mainBar")
        addSubview(mainBar)

        let stack = mainStack
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        mainBar.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: mainBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: mainBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: mainBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: mainBar.bottomAnchor)
        ])

        dragGrip.image = makeDragGripImage()
        dragGrip.imageScaling = .scaleNone
        dragGrip.hoverTitle = "拖动工具栏"
        dragGrip.hoverDetail = "按住拖拽可自由移动位置"
        dragGrip.onHoverChange = { [weak self] view, entered, t, d in
            if entered {
                self?.tooltipController.buttonDidEnter(view, title: t, detail: d)
            } else {
                self?.tooltipController.buttonDidExit(view)
            }
        }
        dragGrip.setAccessibilityIdentifier("toolbar.dragGrip")
        dragGrip.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragGrip.widthAnchor.constraint(equalToConstant: 20),
            dragGrip.heightAnchor.constraint(equalToConstant: 32)
        ])
        func addDivider() {
            let divider = makeDivider()
            stack.addArrangedSubview(divider)
            stack.setCustomSpacing(6, after: divider)
        }

        stack.addArrangedSubview(dragGrip)
        addDivider()

        let tools: [(AnnotationTool, String, String, String)] = [
            (.rectangle, "rectangle", "矩形标注", "框选重点区域"),
            (.ellipse, "circle", "椭圆标注", "圈出重点内容"),
            (.arrow, "arrow.up.right", "箭头标注", "绘制指向箭头"),
            (.line, "line.diagonal", "直线 / 折线", "绘制水平直线、垂直直线、自由斜线或连续折线"),
            (.brush, "scribble", "画笔涂鸦", "自由手绘线条"),
            (.mosaic, "checkerboard.rectangle", "像素马赛克", "涂抹真实像素格马赛克（防 Depix 还原）"),
            (.solidMask, "square.fill", "色块遮罩", "纯色涂抹遮挡敏感信息，支持在下方选色"),
            (.text, "t.square", "添加文字", "在截图上输入文字说明"),
            (.emoji, "face.smiling", "添加表情", "选择表情后点击选区放置，按住拖拽可定大小")
        ]

        for (tool, symbol, title, detail) in tools {
            let btn = makeIconButton(symbol: symbol, title: title, detail: detail, action: #selector(toolButtonClicked(_:)))
            btn.tag = tagForTool(tool)
            btn.setAccessibilityIdentifier("toolbar.tool.\(tool)")
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        let insertImageButton = makeIconButton(
            symbol: "photo.badge.plus",
            title: "插入图片",
            detail: "从本地选择图片，插入后可拖拽移动、拖动四角等比缩放",
            action: #selector(insertImageClicked)
        )
        insertImageButton.setAccessibilityIdentifier("toolbar.insertImage")
        stack.addArrangedSubview(insertImageButton)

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

        addDivider()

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
            detail: "点击选择录制选区 MP4 视频的系统声音与麦克风音源",
            action: #selector(recordVideoMenuClicked)
        )
        recordVideoButton.setAccessibilityIdentifier("toolbar.recordVideo")
        stack.addArrangedSubview(recordVideoButton)

        addDivider()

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

        addDivider()

        let cancelBtn = makeIconButton(symbol: "xmark", title: "取消截图", detail: "放弃本次截图并退出（按 Esc 可退出）", action: #selector(cancelClicked), weight: .regular)
        cancelBtn.contentTintColor = cancelRed
        cancelBtn.setAccessibilityIdentifier("toolbar.cancel")
        stack.addArrangedSubview(cancelBtn)

        doneButton = makeIconButton(symbol: "checkmark", title: "完成并复制", detail: "确认截图并复制到剪贴板", action: #selector(doneClicked), weight: .semibold)
        doneButton.contentTintColor = weChatGreen
        doneButton.setAccessibilityIdentifier("toolbar.done")
        stack.addArrangedSubview(doneButton)
    }

    func setupStyleBar() {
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

        let normalLineColor = NSColor(srgbRed: 0.35, green: 0.35, blue: 0.35, alpha: 1.0)
        let lineModes: [(LineOrientation, Int, String, String, String)] = [
            (.horizontal, 0, "水平直线", "拖拽绘制严格水平的直线", "horizontal"),
            (.vertical, 1, "垂直直线", "拖拽绘制严格垂直的直线", "vertical"),
            (.free, 2, "自由斜线", "任意角度直线，按住 Shift 可临时吸附 45° / 水平 / 垂直", "free"),
            (.polyline, 3, "连续折线", "逐点点击绘制连续线段，双击、回车或右键结束", "polyline")
        ]
        for (mode, tag, title, detail, idSuffix) in lineModes {
            cachedLineModeImages[mode] = (
                normal: makeLineOrientationImage(mode, color: normalLineColor),
                selected: makeLineOrientationImage(mode, color: weChatGreen)
            )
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

        let dotDiameters: [CGFloat] = [7, 11, 15]
        let sizeLabels = ["细 / 小", "中", "粗 / 大"]
        let normalDotColor = NSColor(srgbRed: 0.38, green: 0.38, blue: 0.38, alpha: 1.0)
        cachedSizeDotImages = dotDiameters.map { d in
            (normal: makeCircleImage(diameter: d, color: normalDotColor),
             selected: makeCircleImage(diameter: d, color: weChatGreen))
        }
        for (idx, _) in dotDiameters.enumerated() {
            let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
            btn.isBordered = false
            btn.title = ""
            btn.tag = idx
            btn.hoverTitle = sizeLabels[idx]
            btn.hoverDetail = ""
            btn.onHoverChange = { [weak self] button, entered, t, d in
                if entered {
                    self?.tooltipController.buttonDidEnter(button, title: t, detail: d)
                } else {
                    self?.tooltipController.buttonDidExit(button)
                }
            }
            btn.target = self
            btn.action = #selector(sizeClicked(_:))
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 14
            btn.image = cachedSizeDotImages[idx].normal
            btn.setAccessibilityIdentifier("toolbar.size.\(idx)")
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
            btn.layer?.borderColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.18).cgColor
            btn.setAccessibilityIdentifier("toolbar.color.\(idx)")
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

    func setupEmojiBar() {
        applyCardStyle(to: emojiBar)
        emojiBar.setAccessibilityIdentifier("toolbar.emojiBar")
        addSubview(emojiBar)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = emojiSpacing
        stack.edgeInsets = NSEdgeInsets(top: emojiVerticalPadding, left: emojiHorizontalPadding,
                                        bottom: emojiVerticalPadding, right: emojiHorizontalPadding)
        stack.translatesAutoresizingMaskIntoConstraints = false
        emojiBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: emojiBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: emojiBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: emojiBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: emojiBar.bottomAnchor)
        ])
        for symbols in Self.emojiRows {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = emojiSpacing
            for symbol in symbols {
                let button = ToolbarEmojiButton(title: symbol, target: self, action: #selector(emojiClicked(_:)))
                button.isBordered = false
                button.font = NSFont.systemFont(ofSize: 23)
                button.wantsLayer = true
                button.layer?.cornerRadius = 7
                button.setAccessibilityIdentifier("toolbar.emoji.\(symbol)")
                button.onMouseMoved = { [weak self] event in self?.onEmojiMouseMoved?(event) }
                button.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: emojiButtonSize),
                    button.heightAnchor.constraint(equalToConstant: emojiButtonSize)
                ])
                emojiButtons.append(button)
                row.addArrangedSubview(button)
            }
            stack.addArrangedSubview(row)
        }
        refreshEmojiSelection()
    }

    func refreshEmojiSelection() {
        for button in emojiButtons {
            button.isEmojiSelected = (button.title == selectedEmoji)
        }
    }

    func refreshDragToggleButton() {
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

    func refreshWatermarkButton() {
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

    func refreshToolButtons() {
        for (tool, btn) in toolButtons {
            let isSelected = (tool == activeTool)
            btn.isToolActive = isSelected
            btn.contentTintColor = isSelected ? weChatGreen : iconNormalColor
        }
    }

    func refreshStyleSelection() {
        let showLineModes = (activeTool == .line)
        lineOrientationDivider?.isHidden = !showLineModes
        for (mode, btn) in lineOrientationButtons {
            btn.isHidden = !showLineModes
            if showLineModes {
                let selected = (mode == style.lineOrientation)
                btn.isToolActive = selected
                if let pair = cachedLineModeImages[mode] {
                    btn.image = selected ? pair.selected : pair.normal
                }
            }
        }

        let selectedSizeIdx: Int
        if activeTool == .text {
            selectedSizeIdx = AnnotationStyle.fontSizes.firstIndex(of: style.fontSize) ?? 1
        } else if activeTool == .mosaic || activeTool == .solidMask {
            selectedSizeIdx = AnnotationStyle.mosaicSizes.firstIndex(of: style.mosaicBlockSize) ?? 1
        } else {
            selectedSizeIdx = AnnotationStyle.lineWidths.firstIndex(of: style.lineWidth) ?? 0
        }

        for (idx, btn) in sizeButtons.enumerated() {
            let selected = (idx == selectedSizeIdx)
            btn.isToolActive = selected
            if idx < cachedSizeDotImages.count {
                btn.image = selected ? cachedSizeDotImages[idx].selected : cachedSizeDotImages[idx].normal
            }
        }

        let hideColors = (activeTool == .mosaic)
        styleDivider?.isHidden = hideColors
        for (idx, btn) in colorButtons.enumerated() {
            btn.isHidden = hideColors
            let isSelected = (AnnotationStyle.palette[idx] == style.color)
            btn.layer?.borderWidth = isSelected ? 2.5 : 1.0
            btn.layer?.borderColor = isSelected ? weChatGreen.cgColor : NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.18).cgColor
        }
    }

    func makeIconButton(
        symbol: String,
        title: String,
        detail: String,
        action: Selector,
        customSymbol: String? = nil,
        weight: NSFont.Weight = .light
    ) -> ToolbarIconButton {
        // The extra image tool should not undo the compact v1.3.3 toolbar layout.
        let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 36, height: 38))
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
            btn.widthAnchor.constraint(equalToConstant: 36),
            btn.heightAnchor.constraint(equalToConstant: 38)
        ])
        return btn
    }

    func makeDragGripImage() -> NSImage {
        let size = NSSize(width: 14, height: 20)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            let r: CGFloat = 1.35
            let cols: [CGFloat] = [4.5, 9.5]
            let rows: [CGFloat] = [5.5, 10.0, 14.5]
            for x in cols {
                for y in rows {
                    NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
                }
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.10).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 22)
        ])
        return v
    }

    func makeLineOrientationImage(_ orientation: LineOrientation, color: NSColor) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        return NSImage(size: size, flipped: false) { _ in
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
    }

    func makeCircleImage(diameter: CGFloat, color: NSColor) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    func makeGIFBadgeImage() -> NSImage {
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

    func tagForTool(_ tool: AnnotationTool) -> Int {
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

    func toolForTag(_ tag: Int) -> AnnotationTool {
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
}
