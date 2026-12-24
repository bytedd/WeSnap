import Cocoa

/// Inline WeChat-style side panel displayed right beside the screenshot selection inside CaptureOverlayView.
final class OCRSidePanelView: NSView {
    var onClose: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "提取文字")
    private let statusLabel = NSTextField(labelWithString: "正在离线识别...")
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private var activeRequestID = UUID()
    private var activeOCRToken: OCRRequestToken?
    private let weChatGreen = WeSnapTheme.green

    deinit {
        activeOCRToken?.cancel()
    }

    func cancelActiveOCR() {
        activeOCRToken?.cancel()
        activeOCRToken = nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let contentW = max(120, scrollView.contentSize.width)
        if abs(textView.frame.width - contentW) > 0.5 {
            textView.frame.size.width = contentW
            textView.textContainer?.containerSize = NSSize(width: contentW, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    private func setupUI() {
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.985, alpha: 0.97).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.10).cgColor
        shadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowBlurRadius = 14
            s.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.24)
            return s
        }()

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(frame: .zero)
        closeBtn.isBordered = false
        closeBtn.title = ""
        closeBtn.toolTip = "关闭文字面板"
        closeBtn.target = self
        closeBtn.action = #selector(closeTapped)
        closeBtn.setAccessibilityIdentifier("ocrSidePanel.closeBtn")
        if let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭") {
            closeBtn.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        }
        closeBtn.contentTintColor = NSColor(calibratedWhite: 0.45, alpha: 1.0)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(titleLabel)
        header.addSubview(closeBtn)

        let topDivider = NSView()
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let initialW = max(200, frame.width)
        textView.frame = NSRect(x: 0, y: 0, width: initialW, height: max(120, frame.height - 82))
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
        textView.insertionPointColor = weChatGreen
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        textView.defaultParagraphStyle = para
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1.0),
            .paragraphStyle: para
        ]
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.containerSize = NSSize(width: initialW, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityIdentifier("ocrSidePanel.textView")
        scrollView.documentView = textView

        let bottomDivider = NSView()
        bottomDivider.wantsLayer = true
        bottomDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = WeSnapTheme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityIdentifier("ocrSidePanel.statusLabel")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let mergeBtn = NSButton(title: "合并换行", target: self, action: #selector(copyMergedText))
        mergeBtn.bezelStyle = .rounded
        mergeBtn.controlSize = .small
        mergeBtn.setAccessibilityIdentifier("ocrSidePanel.mergeBtn")
        mergeBtn.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = NSButton(title: "复制全部", target: self, action: #selector(copyAllText))
        copyBtn.bezelStyle = .rounded
        copyBtn.controlSize = .small
        copyBtn.contentTintColor = weChatGreen
        copyBtn.setAccessibilityIdentifier("ocrSidePanel.copyBtn")
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        footer.addSubview(statusLabel)
        footer.addSubview(mergeBtn)
        footer.addSubview(copyBtn)

        addSubview(header)
        addSubview(topDivider)
        addSubview(scrollView)
        addSubview(bottomDivider)
        addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 24),
            closeBtn.heightAnchor.constraint(equalToConstant: 24),

            topDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footer.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 42),

            statusLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: mergeBtn.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            copyBtn.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            copyBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            mergeBtn.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -6),
            mergeBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
    }

    /// Immediately displays precomputed Live-Text OCR lines without running a redundant Vision pass.
    func displayPrecomputedLines(_ lines: [OCRRecognizedLine]) {
        activeOCRToken?.cancel()
        activeOCRToken = nil
        activeRequestID = UUID()
        let boxes = lines.map { OCRTextBox(text: $0.text, boundingBox: $0.boundingBox) }
        let formatted = OCREngine.formatLayoutPreserving(boxes)
        if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusLabel.stringValue = "未检测到文字"
            textView.string = ""
        } else {
            statusLabel.stringValue = "共 \(formatted.count) 字 · 保留原排版"
            textView.string = formatted
        }
    }

    func runOCR(on cgImage: CGImage) {
        activeOCRToken?.cancel()
        let reqID = UUID()
        activeRequestID = reqID
        statusLabel.stringValue = "正在离线识别..."
        textView.string = ""
        activeOCRToken = OCREngine.shared.recognizeText(in: cgImage) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self = self, self.activeRequestID == reqID else { return }
                self.activeOCRToken = nil
                switch result {
                case .success(let text):
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.statusLabel.stringValue = "未检测到文字"
                        self.textView.string = ""
                    } else {
                        self.statusLabel.stringValue = "共 \(text.count) 字 · 保留原排版"
                        self.textView.string = text
                    }
                case .failure(let error):
                    self.statusLabel.stringValue = "识别失败：\(error.localizedDescription)"
                }
            }
        }
    }

    @objc private func copyAllText() {
        let text = textView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show(copied ? "已复制全部文字（保留格式）" : "复制失败，请重试")
    }

    @objc private func copyMergedText() {
        let text = textView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show(copied ? "已合并换行并复制" : "复制失败，请重试")
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

/// Standalone floating OCR panel (used by PinnedWindow and ScrollPreviewWindow).
final class OCRResultPanel: NSPanel {
    private static var activePanels: [OCRResultPanel] = []
    private let textView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "正在离线识别文字...")
    private var activeOCRToken: OCRRequestToken?

    init(previewImage: CGImage, scaleFactor: CGFloat) {
        let safeScale = max(1.0, scaleFactor)
        let panelWidth: CGFloat = 720
        let panelHeight: CGFloat = 480
        let visibleFrame = ScreenCaptureEngine.activeScreenVisibleFrame()
        let rect = NSRect(
            x: visibleFrame.midX - panelWidth / 2,
            y: visibleFrame.midY - panelHeight / 2,
            width: panelWidth,
            height: panelHeight
        )

        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )

        self.title = "提取文字（本地离线 OCR）"
        self.level = .floating
        self.isReleasedWhenClosed = false
        self.appearance = WeSnapTheme.lightAppearance
        self.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        self.minSize = NSSize(width: 500, height: 340)

        setupUI(previewImage: previewImage, scaleFactor: safeScale)
        Self.activePanels.append(self)

        activeOCRToken = OCREngine.shared.recognizeText(in: previewImage) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.activeOCRToken = nil
                switch result {
                case .success(let text):
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.statusLabel.stringValue = "未检测到文字"
                        self.textView.string = ""
                    } else {
                        self.statusLabel.stringValue = "识别完成 · 共 \(text.count) 字（保留原排版）"
                        self.textView.string = text
                    }
                case .failure(let error):
                    self.statusLabel.stringValue = "识别失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func setupUI(previewImage: CGImage, scaleFactor: CGFloat) {
        let root = NSView(frame: contentLayoutRect)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0).cgColor
        contentView = root

        let split = NSSplitView(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false

        let leftContainer = NSView()
        leftContainer.wantsLayer = true
        leftContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.95, alpha: 1.0).cgColor

        let imageView = NSImageView()
        imageView.image = NSImage(
            cgImage: previewImage,
            size: NSSize(width: CGFloat(previewImage.width) / scaleFactor, height: CGFloat(previewImage.height) / scaleFactor)
        )
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        leftContainer.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leftContainer.leadingAnchor, constant: 12),
            imageView.trailingAnchor.constraint(equalTo: leftContainer.trailingAnchor, constant: -12),
            imageView.topAnchor.constraint(equalTo: leftContainer.topAnchor, constant: 12),
            imageView.bottomAnchor.constraint(equalTo: leftContainer.bottomAnchor, constant: -12)
        ])

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        textView.textColor = NSColor(calibratedWhite: 0.14, alpha: 1.0)
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        textView.defaultParagraphStyle = para
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.containerSize = NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView

        split.addArrangedSubview(leftContainer)
        split.addArrangedSubview(scrollView)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        let bottomBar = NSView()
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0).cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = WeSnapTheme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = NSButton(title: "复制全部文字", target: self, action: #selector(copyAllText))
        copyBtn.bezelStyle = .rounded
        copyBtn.contentTintColor = WeSnapTheme.green
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        let copyNoNewlineBtn = NSButton(title: "合并换行并复制", target: self, action: #selector(copyMergedText))
        copyNoNewlineBtn.bezelStyle = .rounded
        copyNoNewlineBtn.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(statusLabel)
        bottomBar.addSubview(copyNoNewlineBtn)
        bottomBar.addSubview(copyBtn)

        root.addSubview(split)
        root.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: root.topAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 48),

            statusLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyNoNewlineBtn.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            copyBtn.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -14),
            copyBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            copyNoNewlineBtn.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -10),
            copyNoNewlineBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor)
        ])

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            split.setPosition(self.frame.width * 0.42, ofDividerAt: 0)
        }
    }

    @objc private func copyAllText() {
        let text = textView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show(copied ? "已复制识别文字" : "复制失败，请重试")
    }

    @objc private func copyMergedText() {
        let text = textView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show(copied ? "已合并换行并复制" : "复制失败，请重试")
    }

    override func close() {
        activeOCRToken?.cancel()
        activeOCRToken = nil
        super.close()
        Self.activePanels.removeAll { $0 === self }
    }

    static func closeAll() {
        let panels = activePanels
        activePanels.removeAll()
        for p in panels { p.close() }
    }

    static func show(for cgImage: CGImage, scaleFactor: CGFloat) {
        let panel = OCRResultPanel(previewImage: cgImage, scaleFactor: scaleFactor)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}
