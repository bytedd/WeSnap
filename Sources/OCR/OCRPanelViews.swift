import Cocoa

/// Shared NSTextView configuration & clipboard helpers for both inline and floating OCR panels.
@MainActor
private enum OCRPanelTextHelper {
    static func configure(
        textView: NSTextView,
        initialWidth: CGFloat,
        initialHeight: CGFloat,
        drawsBackground: Bool,
        backgroundColor: NSColor? = nil
    ) {
        let w = max(160, initialWidth)
        let h = max(120, initialHeight)
        textView.frame = NSRect(x: 0, y: 0, width: w, height: h)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = drawsBackground
        if let backgroundColor {
            textView.backgroundColor = backgroundColor
        }
        textView.textColor = WeSnapTheme.textPrimary
        textView.insertionPointColor = WeSnapTheme.green
        let font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        textView.font = font
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        textView.defaultParagraphStyle = para
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: WeSnapTheme.textPrimary,
            .paragraphStyle: para
        ]
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.containerSize = NSSize(
            width: max(1, w - textView.textContainerInset.width * 2),
            height: CGFloat.greatestFiniteMagnitude
        )
    }

    static func syncContainerWidth(textView: NSTextView, scrollView: NSScrollView) {
        let contentW = max(120, scrollView.contentSize.width)
        if abs(textView.frame.width - contentW) > 0.5 {
            textView.frame.size.width = contentW
            let inset = textView.textContainerInset.width
            textView.textContainer?.containerSize = NSSize(
                width: max(1, contentW - inset * 2),
                height: CGFloat.greatestFiniteMagnitude
            )
        }
    }

    static func setFormattedText(_ text: String, on textView: NSTextView) {
        let attrs = textView.typingAttributes
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    static func copyTextToPasteboard(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Inline WeChat-style side panel displayed right beside the screenshot selection inside CaptureOverlayView.
final class OCRSidePanelView: NSView {
    var onClose: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "提取文字")
    private let statusLabel = NSTextField(labelWithString: "正在离线识别...")
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private var activeRequestID = UUID()
    private var activeOCRToken: OCRRequestToken?
    private var statusRestoreTask: Task<Void, Never>?
    private var lastPermanentStatus: String = "正在离线识别..."
    private let weChatGreen = WeSnapTheme.green

    deinit {
        activeOCRToken?.cancel()
        statusRestoreTask?.cancel()
    }

    func cancelActiveOCR() {
        activeOCRToken?.cancel()
        activeOCRToken = nil
        statusRestoreTask?.cancel()
        statusRestoreTask = nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        OCRPanelTextHelper.syncContainerWidth(textView: textView, scrollView: scrollView)
    }

    private func setupUI() {
        WeSnapTheme.applyFloatingCardStyle(to: self, cornerRadius: 10, withShadow: true)

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = WeSnapTheme.textPrimary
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
        closeBtn.contentTintColor = WeSnapTheme.textSecondary
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(titleLabel)
        header.addSubview(closeBtn)

        let topDivider = NSView()
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = WeSnapTheme.groupedCardBorder.cgColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        OCRPanelTextHelper.configure(
            textView: textView,
            initialWidth: max(200, frame.width),
            initialHeight: max(120, frame.height - 82),
            drawsBackground: false
        )
        textView.setAccessibilityIdentifier("ocrSidePanel.textView")
        scrollView.documentView = textView

        let bottomDivider = NSView()
        bottomDivider.wantsLayer = true
        bottomDivider.layer?.backgroundColor = WeSnapTheme.groupedCardBorder.cgColor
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

    private func setPermanentStatus(_ status: String) {
        statusRestoreTask?.cancel()
        statusRestoreTask = nil
        lastPermanentStatus = status
        statusLabel.stringValue = status
    }

    private func flashCopyConfirmation(_ message: String) {
        statusRestoreTask?.cancel()
        statusLabel.stringValue = message
        let restoreText = lastPermanentStatus
        statusRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.statusLabel.stringValue = restoreText
        }
    }

    /// Immediately displays precomputed Live-Text OCR lines without running a redundant Vision pass.
    func displayPrecomputedLines(_ lines: [OCRRecognizedLine]) {
        activeOCRToken?.cancel()
        activeOCRToken = nil
        activeRequestID = UUID()
        let boxes = lines.map { OCRTextBox(text: $0.text, boundingBox: $0.boundingBox) }
        let formatted = OCREngine.formatLayoutPreserving(boxes)
        if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setPermanentStatus("未检测到文字")
            OCRPanelTextHelper.setFormattedText("", on: textView)
        } else {
            setPermanentStatus("共 \(OCREngine.nonWhitespaceCharacterCount(in: formatted)) 字 · 保留原排版")
            OCRPanelTextHelper.setFormattedText(formatted, on: textView)
        }
    }

    func runOCR(on cgImage: CGImage) {
        activeOCRToken?.cancel()
        let reqID = UUID()
        activeRequestID = reqID
        setPermanentStatus("正在离线识别...")
        OCRPanelTextHelper.setFormattedText("", on: textView)
        activeOCRToken = OCREngine.shared.recognizeText(in: cgImage) { [weak self] result in
            guard let self = self, self.activeRequestID == reqID else { return }
            self.activeOCRToken = nil
            switch result {
            case .success(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.setPermanentStatus("未检测到文字")
                    OCRPanelTextHelper.setFormattedText("", on: self.textView)
                } else {
                    self.setPermanentStatus("共 \(OCREngine.nonWhitespaceCharacterCount(in: text)) 字 · 保留原排版")
                    OCRPanelTextHelper.setFormattedText(text, on: self.textView)
                }
            case .failure(let error):
                self.setPermanentStatus("识别失败：\(error.localizedDescription)")
            }
        }
    }

    @objc private func copyAllText() {
        if OCRPanelTextHelper.copyTextToPasteboard(textView.string) {
            flashCopyConfirmation("已复制全部文字")
        }
    }

    @objc private func copyMergedText() {
        let merged = OCREngine.mergeWrappedLines(textView.string)
        if OCRPanelTextHelper.copyTextToPasteboard(merged) {
            flashCopyConfirmation("已合并换行并复制")
        }
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

/// Standalone floating OCR panel (used by PinnedWindow).
final class OCRResultPanel: NSPanel, NSWindowDelegate {
    private static var activePanels: [OCRResultPanel] = []
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "正在离线识别文字...")
    private var activeOCRToken: OCRRequestToken?
    private var statusRestoreTask: Task<Void, Never>?
    private var lastPermanentStatus: String = "正在离线识别文字..."

    init(previewImage: CGImage, scaleFactor: CGFloat) {
        let safeScale = max(1.0, scaleFactor)
        let panelWidth: CGFloat = 720
        let panelHeight: CGFloat = 480
        let visibleFrame = ScreenCaptureEngine.activeScreenVisibleFrame()
        let cascadeIndex = Self.activePanels.count % 6
        let offset = CGFloat(cascadeIndex) * 24.0
        let originX = min(visibleFrame.maxX - panelWidth, max(visibleFrame.minX, visibleFrame.midX - panelWidth / 2 + offset))
        let originY = max(visibleFrame.minY, min(visibleFrame.maxY - panelHeight, visibleFrame.midY - panelHeight / 2 - offset))
        let rect = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)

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
        self.backgroundColor = NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0)
        self.minSize = NSSize(width: 500, height: 340)
        self.delegate = self

        setupUI(previewImage: previewImage, scaleFactor: safeScale)
        Self.activePanels.append(self)

        activeOCRToken = OCREngine.shared.recognizeText(in: previewImage) { [weak self] result in
            guard let self = self else { return }
            self.activeOCRToken = nil
            switch result {
            case .success(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.setPermanentStatus("未检测到文字")
                    OCRPanelTextHelper.setFormattedText("", on: self.textView)
                } else {
                    self.setPermanentStatus("识别完成 · 共 \(OCREngine.nonWhitespaceCharacterCount(in: text)) 字（保留原排版）")
                    OCRPanelTextHelper.setFormattedText(text, on: self.textView)
                }
            case .failure(let error):
                self.setPermanentStatus("识别失败：\(error.localizedDescription)")
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        OCRPanelTextHelper.syncContainerWidth(textView: textView, scrollView: scrollView)
    }

    private func setupUI(previewImage: CGImage, scaleFactor: CGFloat) {
        let root = NSView(frame: contentLayoutRect)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0).cgColor
        contentView = root

        let split = NSSplitView(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false

        let leftContainer = NSView()
        leftContainer.wantsLayer = true
        leftContainer.layer?.backgroundColor = WeSnapTheme.controlFill.cgColor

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

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0)
        OCRPanelTextHelper.configure(
            textView: textView,
            initialWidth: 400,
            initialHeight: 400,
            drawsBackground: true,
            backgroundColor: NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0)
        )
        textView.setAccessibilityIdentifier("ocrResultPanel.textView")
        scrollView.documentView = textView

        split.addArrangedSubview(leftContainer)
        split.addArrangedSubview(scrollView)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        let bottomBar = NSView()
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1.0).cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = WeSnapTheme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityIdentifier("ocrResultPanel.statusLabel")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = NSButton(title: "复制全部文字", target: self, action: #selector(copyAllText))
        copyBtn.bezelStyle = .rounded
        copyBtn.contentTintColor = WeSnapTheme.green
        copyBtn.setAccessibilityIdentifier("ocrResultPanel.copyBtn")
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        let copyNoNewlineBtn = NSButton(title: "合并换行并复制", target: self, action: #selector(copyMergedText))
        copyNoNewlineBtn.bezelStyle = .rounded
        copyNoNewlineBtn.setAccessibilityIdentifier("ocrResultPanel.mergeBtn")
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
            OCRPanelTextHelper.syncContainerWidth(textView: self.textView, scrollView: self.scrollView)
        }
    }

    private func setPermanentStatus(_ status: String) {
        statusRestoreTask?.cancel()
        statusRestoreTask = nil
        lastPermanentStatus = status
        statusLabel.stringValue = status
    }

    private func flashCopyConfirmation(_ message: String) {
        statusRestoreTask?.cancel()
        statusLabel.stringValue = message
        let restoreText = lastPermanentStatus
        statusRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.statusLabel.stringValue = restoreText
        }
    }

    @objc private func copyAllText() {
        if OCRPanelTextHelper.copyTextToPasteboard(textView.string) {
            flashCopyConfirmation("已复制全部文字")
        }
    }

    @objc private func copyMergedText() {
        let merged = OCREngine.mergeWrappedLines(textView.string)
        if OCRPanelTextHelper.copyTextToPasteboard(merged) {
            flashCopyConfirmation("已合并换行并复制")
        }
    }

    override func close() {
        activeOCRToken?.cancel()
        activeOCRToken = nil
        statusRestoreTask?.cancel()
        statusRestoreTask = nil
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
