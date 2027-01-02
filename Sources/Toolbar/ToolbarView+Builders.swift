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
        dragGrip.setAccessibilityLabel("拖动工具栏")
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

        func addTool(_ tool: AnnotationTool, symbol: String, title: String, detail: String,
                     menu: Bool = false) -> ToolbarIconButton {
            let button = makeIconButton(symbol: symbol, title: title, detail: detail,
                                        action: #selector(toolButtonClicked(_:)), width: menu ? Self.menuButtonWidth : 36)
            if menu { button.image = makeMenuSymbol(symbol, accessibilityDescription: title) }
            button.tag = tagForTool(tool)
            button.setAccessibilityIdentifier("toolbar.tool.\(tool)")
            toolButtons[tool] = button
            stack.addArrangedSubview(button)
            return button
        }

        _ = addTool(.rectangle, symbol: "rectangle", title: "矩形标注", detail: "框选重点区域")
        let ellipse = addTool(.ellipse, symbol: "circle", title: "椭圆标注", detail: "圈出重点内容")
        let arrow = addTool(.arrow, symbol: "arrow.up.right", title: "箭头标注", detail: "绘制指向箭头")
        let line = addTool(.line, symbol: "line.diagonal", title: "直线 / 折线",
                           detail: "绘制水平直线、垂直直线、自由斜线或连续折线")
        let brush = addTool(.brush, symbol: "scribble", title: "画笔涂鸦", detail: "自由手绘线条")
        let text = addTool(.text, symbol: "t.square", title: "添加文字", detail: "在截图上输入文字说明")
        text.image = makeTextAnnotationImage()
        _ = addTool(.emoji, symbol: "plus.square", title: "插入内容",
                    detail: "选择表情或插入本地图片", menu: true)

        addDivider()
        _ = addTool(.mosaic, symbol: "checkerboard.rectangle", title: "像素马赛克",
                    detail: "涂抹真实像素格马赛克（防 Depix 还原）")
        _ = addTool(.solidMask, symbol: "square.fill", title: "色块遮罩",
                    detail: "纯色涂抹遮挡敏感信息，支持在下方选色")
        addDivider()

        undoButton = makeIconButton(symbol: "arrow.uturn.backward", title: "撤销", detail: "撤销上一步标注（⌘Z）", action: #selector(undoClicked), weight: .regular)
        undoButton.setAccessibilityIdentifier("toolbar.undo")
        redoButton = makeIconButton(symbol: "arrow.uturn.forward", title: "重做", detail: "恢复已撤销的标注（⇧⌘Z）", action: #selector(redoClicked), weight: .regular)
        redoButton.setAccessibilityIdentifier("toolbar.redo")
        setUndoRedoEnabled(canUndo: false, canRedo: false)
        stack.addArrangedSubview(undoButton)
        stack.addArrangedSubview(redoButton)

        optionsButton = makeIconButton(symbol: "slider.horizontal.3", title: "编辑选项",
                                      detail: "标注拖动、水印调整及其他操作", action: #selector(optionsMenuClicked),
                                      width: Self.menuButtonWidth)
        optionsButton.image = makeMenuSymbol("slider.horizontal.3", accessibilityDescription: "编辑选项")
        optionsButton.setAccessibilityIdentifier("toolbar.options")
        stack.addArrangedSubview(optionsButton)
        addDivider()

        let ocr = makeIconButton(symbol: "text.viewfinder", title: "提取文字", detail: "离线识别选区内的中英文文字", action: #selector(ocrClicked))
        ocr.setAccessibilityIdentifier("toolbar.ocr")
        stack.addArrangedSubview(ocr)

        recordVideoButton = makeIconButton(symbol: "video", title: "录制选区",
            detail: "选择 GIF 动图或 MP4 视频（可选择音源）", action: #selector(recordVideoMenuClicked),
            width: Self.menuButtonWidth)
        recordVideoButton.image = makeMenuSymbol("video", accessibilityDescription: "录制选区")
        recordVideoButton.setAccessibilityIdentifier("toolbar.recordVideo")
        stack.addArrangedSubview(recordVideoButton)
        addDivider()

        let pin = makeIconButton(symbol: "pin", title: "贴图置顶", detail: "将截图悬浮钉在桌面最上层", action: #selector(pinClicked))
        pin.setAccessibilityIdentifier("toolbar.pin")
        stack.addArrangedSubview(pin)

        let save = makeIconButton(symbol: "square.and.arrow.down", title: "保存图片", detail: "将截图导出为 PNG 文件", action: #selector(saveClicked))
        save.setAccessibilityIdentifier("toolbar.save")
        stack.addArrangedSubview(save)

        let cancel = makeIconButton(symbol: "xmark", title: "取消截图",
            detail: "放弃本次截图并退出（按 Esc 可退出）", action: #selector(cancelClicked))
        cancel.isCancelAction = true
        cancel.setAccessibilityIdentifier("toolbar.cancel")
        stack.addArrangedSubview(cancel)

        doneButton = makeIconButton(symbol: "checkmark", title: "完成并复制", detail: "确认截图并复制到剪贴板",
                                    action: #selector(doneClicked), weight: .semibold, width: 76)
        doneButton.isPrimaryAction = true
        doneButton.imagePosition = .imageLeading
        doneButton.contentTintColor = .white
        doneButton.image = makeCopyCheckmarkImage()
        updateDoneTitle(enabled: true)
        doneButton.setAccessibilityIdentifier("toolbar.done")
        stack.addArrangedSubview(doneButton)

        overflowCandidates = [pin, redoButton, ellipse, line, save, ocr, brush, arrow, text]
        refreshOptionsButton()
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

        let normalLineColor = iconNormalColor
        let lineModes: [(LineOrientation, Int, String, String, String)] = [
            (.horizontal, 0, "水平直线", "拖拽绘制严格水平的直线", "horizontal"),
            (.vertical, 1, "垂直直线", "拖拽绘制严格垂直的直线", "vertical"),
            (.free, 2, "自由斜线", "任意角度直线，按住 Shift 可临时吸附 45° / 水平 / 垂直", "free"),
            (.polyline, 3, "连续折线", "逐点点击绘制连续线段，双击、回车或右键结束", "polyline")
        ]
        for (mode, tag, title, detail, idSuffix) in lineModes {
            cachedLineModeImages[mode] = (
                normal: makeLineOrientationImage(mode, color: normalLineColor),
                selected: makeLineOrientationImage(mode, color: WeSnapTheme.greenText)
            )
            let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
            btn.isBordered = false
            btn.title = ""
            btn.tag = tag
            btn.hoverTitle = title
            btn.hoverDetail = detail
            btn.setAccessibilityLabel(title)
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
             selected: makeCircleImage(diameter: d, color: WeSnapTheme.greenText))
        }
        cachedTextSizeImages = [12.0, 15.0, 19.0].map { size in
            (normal: makeLetterImage("A", fontSize: size, color: normalDotColor),
             selected: makeLetterImage("A", fontSize: size, color: WeSnapTheme.greenText))
        }
        cachedMosaicSizeImages = [6, 4, 3].map { count in
            (normal: makeMosaicSizeImage(gridCount: count, color: normalDotColor),
             selected: makeMosaicSizeImage(gridCount: count, color: WeSnapTheme.greenText))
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
            let colorNames = ["红色", "黄色", "蓝色", "绿色", "黑色", "白色"]
            btn.setAccessibilityLabel(colorNames[idx])
            btn.toolTip = colorNames[idx]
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
        stack.alignment = .leading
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

        let imageButton = makeIconButton(symbol: "photo", title: "插入本地图片…",
                                         detail: "选择本地图片作为标注", action: #selector(insertImageClicked),
                                         width: CGFloat(Self.emojiRows[0].count) * emojiButtonSize +
                                             CGFloat(Self.emojiRows[0].count - 1) * emojiSpacing,
                                         height: imageInsertHeight)
        imageButton.title = "插入本地图片…"
        imageButton.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        imageButton.imagePosition = .imageLeading
        imageButton.alignment = .left
        imageButton.setAccessibilityIdentifier("toolbar.insertImage")
        stack.addArrangedSubview(imageButton)

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = WeSnapTheme.floatingCardBorder.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(divider)
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalTo: imageButton.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1)
        ])

        let label = NSTextField(labelWithString: "选择表情")
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = WeSnapTheme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false
        label.heightAnchor.constraint(equalToConstant: emojiLabelHeight).isActive = true
        stack.addArrangedSubview(label)

        for symbols in Self.emojiRows {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = emojiSpacing
            for symbol in symbols {
                let button = ToolbarEmojiButton(title: symbol, target: self, action: #selector(emojiClicked(_:)))
                button.isBordered = false
                button.font = NSFont.systemFont(ofSize: 22)
                button.wantsLayer = true
                button.layer?.cornerRadius = 7
                button.setAccessibilityIdentifier("toolbar.emoji.\(symbol)")
                button.setAccessibilityLabel(symbol)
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
            button.setAccessibilityValue(button.isEmojiSelected ? "已选中" : "未选中")
        }
    }

    func refreshOptionsButton() {
        guard let button = optionsButton else { return }
        let hiddenToolSelected = toolButtons[activeTool]?.isHidden == true
        button.isToolActive = isWatermarkEditEnabled || hiddenToolSelected
        button.contentTintColor = button.isToolActive ? WeSnapTheme.greenText : iconNormalColor
        button.showsStatusIndicator = !isAnnotationDragEnabled
        button.hoverTitle = isWatermarkEditEnabled ? "编辑选项 · 正在调整水印" : "编辑选项"
        button.hoverDetail = isAnnotationDragEnabled ? "允许拖动标注；本次水印调整" : "已关闭标注拖动；点击可恢复"
        if overflowCandidates.contains(where: \.isHidden) {
            button.hoverDetail += "；其他工具"
        }
        button.setAccessibilityLabel(button.hoverTitle)
        button.setAccessibilityValue(button.hoverDetail)
    }

    func updateDoneTitle(enabled: Bool) {
        doneButton.attributedTitle = NSAttributedString(string: enabled ? "复制" : "复制中…", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        doneButton.setAccessibilityLabel(enabled ? "完成并复制" : "正在复制截图")
    }

    func refreshToolButtons() {
        for (tool, btn) in toolButtons {
            let isSelected = (tool == activeTool)
            btn.isToolActive = isSelected
            btn.contentTintColor = isSelected ? WeSnapTheme.greenText : iconNormalColor
            btn.setAccessibilityValue(isSelected ? "已选中" : "未选中")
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
                btn.setAccessibilityValue(selected ? "已选中" : "未选中")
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

        let sizeImages: [(normal: NSImage, selected: NSImage)]
        switch activeTool {
        case .text: sizeImages = cachedTextSizeImages
        case .mosaic: sizeImages = cachedMosaicSizeImages
        default: sizeImages = cachedSizeDotImages
        }
        for (idx, btn) in sizeButtons.enumerated() {
            let selected = (idx == selectedSizeIdx)
            btn.isToolActive = selected
            let title: String
            switch activeTool {
            case .text: title = "字号 \(Int(AnnotationStyle.fontSizes[idx]))"
            case .mosaic: title = "像素格大小 \(Int(AnnotationStyle.mosaicSizes[idx]))"
            case .solidMask: title = ["遮罩笔刷 · 细", "遮罩笔刷 · 中", "遮罩笔刷 · 粗"][idx]
            default: title = "线宽 \(AnnotationStyle.lineWidths[idx])"
            }
            btn.hoverTitle = title
            btn.setAccessibilityLabel(title)
            btn.setAccessibilityValue(selected ? "已选中" : "未选中")
            if idx < sizeImages.count {
                btn.image = selected ? sizeImages[idx].selected : sizeImages[idx].normal
            }
        }

        let hideColors = (activeTool == .mosaic)
        styleDivider?.isHidden = hideColors
        for (idx, btn) in colorButtons.enumerated() {
            btn.isHidden = hideColors
            let isSelected = (AnnotationStyle.palette[idx] == style.color)
            btn.setAccessibilityValue(isSelected ? "已选中" : "未选中")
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
        weight: NSFont.Weight = ToolbarView.symbolWeight,
        width: CGFloat = 36,
        height: CGFloat = 38
    ) -> ToolbarIconButton {
        let btn = ToolbarIconButton(frame: NSRect(x: 0, y: 0, width: width, height: height))
        btn.isBordered = false
        btn.title = ""
        btn.imageScaling = .scaleNone
        btn.hoverTitle = title
        btn.hoverDetail = detail
        btn.setAccessibilityLabel(title)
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
            let cfg = NSImage.SymbolConfiguration(pointSize: Self.symbolPointSize, weight: weight)
            btn.image = img.withSymbolConfiguration(cfg)
        }
        btn.contentTintColor = iconNormalColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: width),
            btn.heightAnchor.constraint(equalToConstant: height)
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
        v.layer?.backgroundColor = WeSnapTheme.textPrimary.withAlphaComponent(0.20).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 26)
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

    func makeMenuSymbol(_ name: String, accessibilityDescription: String) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(.init(pointSize: Self.symbolPointSize, weight: Self.symbolWeight)),
              let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) else { return nil }
        let spacing: CGFloat = 4
        let maxSymbolWidth = Self.menuButtonWidth - 4 - spacing - chevron.size.width
        // Keep wide SF Symbols (especially the camera) within the button while
        // giving all menu controls the same chevron size and separation.
        let scale = min(1, maxSymbolWidth / symbol.size.width)
        let symbolSize = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        let width = ceil(symbolSize.width + spacing + chevron.size.width)
        let height = ceil(max(22, symbolSize.height))
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let iconY = rect.midY - symbolSize.height * 0.5
            symbol.draw(in: CGRect(x: 0, y: iconY, width: symbolSize.width, height: symbolSize.height))
            chevron.draw(in: CGRect(x: rect.maxX - chevron.size.width, y: rect.midY - chevron.size.height * 0.5,
                                    width: chevron.size.width, height: chevron.size.height))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    func makeTextAnnotationImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.8
            path.lineCapStyle = .round
            path.move(to: CGPoint(x: 3, y: 17))
            path.line(to: CGPoint(x: 17, y: 17))
            path.move(to: CGPoint(x: 10, y: 17))
            path.line(to: CGPoint(x: 10, y: 3))
            path.move(to: CGPoint(x: 7.5, y: 3))
            path.line(to: CGPoint(x: 12.5, y: 3))
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "添加文字"
        return image
    }

    private func makeLetterImage(_ letter: String, fontSize: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 24), flipped: false) { rect in
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: color
            ]
            let text = letter as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - size.width * 0.5, y: rect.midY - size.height * 0.5),
                      withAttributes: attributes)
            return true
        }
    }

    private func makeMosaicSizeImage(gridCount: Int, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let step = rect.width / CGFloat(gridCount)
            color.withAlphaComponent(0.14).setFill()
            NSBezierPath(rect: rect).fill()
            color.setFill()
            for y in 0..<gridCount {
                for x in 0..<gridCount where (x + y).isMultiple(of: 2) {
                    NSBezierPath(rect: CGRect(x: CGFloat(x) * step, y: CGFloat(y) * step,
                                              width: step, height: step)).fill()
                }
            }
            return true
        }
    }

    private func makeCopyCheckmarkImage() -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .semibold)) else { return nil }
        let image = NSImage(size: NSSize(width: 26, height: 22), flipped: false) { rect in
            symbol.draw(in: CGRect(x: rect.midX - symbol.size.width * 0.5, y: rect.midY - symbol.size.height * 0.5,
                                   width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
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
