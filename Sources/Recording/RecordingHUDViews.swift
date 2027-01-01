import Cocoa

/// Owns the mouse-transparent recording border window and floating WeSnap 2.0 HUD bar.
@MainActor
final class RecordingOverlayPresenter {
    private var borderWindow: NSPanel?
    private var hudWindow: NSPanel?
    /// Read-only access for native UI regression and documentation rendering.
    var hudContentViewForTesting: NSView? { hudWindow?.contentView }
    private var timerLabel: NSTextField?
    private var gifProgressFillView: NSView?
    private var gifProgressWidthConstraint: NSLayoutConstraint?
    private var hudCardWidth: CGFloat = 446

    func show(
        screenFrame: CGRect,
        selectionRectLocal: CGRect,
        options: RecordingOptions,
        target: AnyObject,
        stopAction: Selector,
        cancelAction: Selector
    ) {
        let globalSel = NSRect(
            x: screenFrame.origin.x + selectionRectLocal.origin.x,
            y: screenFrame.origin.y + selectionRectLocal.origin.y,
            width: selectionRectLocal.width,
            height: selectionRectLocal.height
        )

        // 1. Mouse-transparent recording border + subtle mosaic zone hints + preserved annotations
        let pad: CGFloat = 4
        let borderFrame = globalSel.insetBy(dx: -pad, dy: -pad)
        let bWin = NSPanel(
            contentRect: borderFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bWin.level = .floating
        bWin.isOpaque = false
        bWin.backgroundColor = .clear
        bWin.hasShadow = false
        bWin.isReleasedWhenClosed = false
        bWin.ignoresMouseEvents = true
        bWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let borderView = RecordingBorderView(
            frame: NSRect(origin: .zero, size: borderFrame.size),
            inset: pad,
            mosaicRectsNormalized: options.mosaicRectsNormalized,
            overlayAnnotations: options.overlayAnnotations
        )
        bWin.contentView = borderView
        bWin.orderFrontRegardless()
        self.borderWindow = bWin

        // 2. Enlarged floating control bar outside the recording area
        let isGIF = (options.format == .gif)
        let hudW: CGFloat = isGIF ? 446 : 474
        let hudH: CGFloat = 58
        self.hudCardWidth = hudW
        let margin: CGFloat = 12
        var hudX = globalSel.midX - hudW / 2
        hudX = max(screenFrame.minX + 10, min(screenFrame.maxX - hudW - 10, hudX))
        var hudY = globalSel.minY - hudH - margin
        if hudY < screenFrame.minY + 10 {
            hudY = min(screenFrame.maxY - hudH - 10, globalSel.maxY + margin)
        }

        let hWin = NSPanel(
            contentRect: NSRect(x: hudX, y: hudY, width: hudW, height: hudH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hWin.appearance = WeSnapTheme.lightAppearance
        hWin.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        hWin.isOpaque = false
        hWin.backgroundColor = .clear
        hWin.hasShadow = true
        hWin.isReleasedWhenClosed = false
        hWin.isMovableByWindowBackground = true
        hWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let card = NSView(frame: NSRect(origin: .zero, size: NSSize(width: hudW, height: hudH)))
        WeSnapTheme.applyFloatingCardStyle(to: card, cornerRadius: 16, withShadow: false)
        card.layer?.backgroundColor = NSColor(srgbRed: 0.995, green: 0.995, blue: 0.995, alpha: 0.98).cgColor
        card.layer?.borderColor = NSColor(srgbRed: 0.84, green: 0.86, blue: 0.89, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.masksToBounds = true

        let grip = RecordingDragGripView()
        grip.translatesAutoresizingMaskIntoConstraints = false

        let pulseDot = RecordingPulseDotView()
        pulseDot.translatesAutoresizingMaskIntoConstraints = false

        let badgeContainer = NSView()
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.backgroundColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1.0).cgColor
        badgeContainer.layer?.cornerRadius = 7
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        let badgeLabel = NSTextField(labelWithString: options.format.displayName)
        badgeLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .bold)
        badgeLabel.textColor = WeSnapTheme.textPrimary
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 9),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -9),
            badgeLabel.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
            badgeContainer.heightAnchor.constraint(equalToConstant: 26)
        ])

        var audioView: NSView?
        if !isGIF {
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 4
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false

            let sources: [(enabled: Bool, onSymbol: String, offSymbol: String, title: String)] = [
                (options.captureSystemAudio, "speaker.wave.2.fill", "speaker.slash.fill", "系统声音"),
                (options.captureMicrophone, "mic.fill", "mic.slash.fill", "麦克风")
            ]
            for source in sources {
                let status = source.enabled ? "已启用（本次录制锁定）" : "已关闭"
                if let sym = NSImage(systemSymbolName: source.enabled ? source.onSymbol : source.offSymbol,
                                     accessibilityDescription: "\(source.title)：\(status)") {
                    let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                    let iv = NSImageView(image: sym.withSymbolConfiguration(cfg) ?? sym)
                    iv.contentTintColor = source.enabled ? WeSnapTheme.green : WeSnapTheme.textSecondary
                    iv.toolTip = "\(source.title)：\(status)"
                    iv.setAccessibilityLabel(iv.toolTip)
                    stack.addArrangedSubview(iv)
                }
            }
            audioView = stack
        }

        let tLbl = NSTextField(labelWithString: "")
        tLbl.attributedStringValue = Self.formattedTimerString(elapsedSeconds: 0, isGIF: isGIF)
        tLbl.translatesAutoresizingMaskIntoConstraints = false
        self.timerLabel = tLbl

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.10).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        let stopBtn = RecordingHUDButton(
            title: "停止保存",
            style: .primaryGreen,
            showsStopSquare: true,
            target: target,
            action: stopAction
        )
        stopBtn.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = RecordingHUDButton(
            title: "取消",
            style: .secondaryGray,
            showsStopSquare: false,
            target: target,
            action: cancelAction
        )
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        let contentCenterOffsetY: CGFloat = isGIF ? 1.5 : 0

        for v in [grip, pulseDot, badgeContainer, tLbl, divider, stopBtn, cancelBtn] { card.addSubview(v) }
        if let audioView { card.addSubview(audioView) }

        var constraints: [NSLayoutConstraint] = [
            grip.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 13),
            grip.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            grip.widthAnchor.constraint(equalToConstant: 8),
            grip.heightAnchor.constraint(equalToConstant: 16),

            pulseDot.leadingAnchor.constraint(equalTo: grip.trailingAnchor, constant: 9),
            pulseDot.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            pulseDot.widthAnchor.constraint(equalToConstant: 20),
            pulseDot.heightAnchor.constraint(equalToConstant: 20),

            badgeContainer.leadingAnchor.constraint(equalTo: pulseDot.trailingAnchor, constant: 8),
            badgeContainer.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),

            cancelBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -13),
            cancelBtn.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            cancelBtn.widthAnchor.constraint(equalToConstant: 62),
            cancelBtn.heightAnchor.constraint(equalToConstant: 36),

            stopBtn.trailingAnchor.constraint(equalTo: cancelBtn.leadingAnchor, constant: -8),
            stopBtn.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            stopBtn.widthAnchor.constraint(equalToConstant: 108),
            stopBtn.heightAnchor.constraint(equalToConstant: 36),

            divider.trailingAnchor.constraint(equalTo: stopBtn.leadingAnchor, constant: -13),
            divider.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 24),

            tLbl.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
            tLbl.trailingAnchor.constraint(lessThanOrEqualTo: divider.leadingAnchor, constant: -12)
        ]

        if let audioView {
            constraints.append(contentsOf: [
                audioView.leadingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: 10),
                audioView.centerYAnchor.constraint(equalTo: card.centerYAnchor, constant: contentCenterOffsetY),
                tLbl.leadingAnchor.constraint(equalTo: audioView.trailingAnchor, constant: 14)
            ])
        } else {
            constraints.append(tLbl.leadingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: 12))
        }

        if isGIF {
            let progressTrack = NSView()
            progressTrack.wantsLayer = true
            progressTrack.layer?.backgroundColor = NSColor(srgbRed: 0.92, green: 0.94, blue: 0.96, alpha: 1.0).cgColor
            progressTrack.translatesAutoresizingMaskIntoConstraints = false

            let progressFill = NSView()
            progressFill.wantsLayer = true
            progressFill.layer?.backgroundColor = WeSnapTheme.green.cgColor
            progressFill.translatesAutoresizingMaskIntoConstraints = false

            progressTrack.addSubview(progressFill)
            card.addSubview(progressTrack)
            let fillWidth = progressFill.widthAnchor.constraint(equalToConstant: 0)
            self.gifProgressFillView = progressFill
            self.gifProgressWidthConstraint = fillWidth

            constraints.append(contentsOf: [
                progressTrack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                progressTrack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                progressTrack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                progressTrack.heightAnchor.constraint(equalToConstant: 3.5),

                progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
                progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
                progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
                fillWidth
            ])
        } else {
            self.gifProgressFillView = nil
            self.gifProgressWidthConstraint = nil
        }

        NSLayoutConstraint.activate(constraints)

        hWin.contentView = card
        hWin.orderFrontRegardless()
        self.hudWindow = hWin
    }

    func updateTimer(elapsedSeconds: TimeInterval, isGIF: Bool, gifMaxSeconds: Int) {
        timerLabel?.attributedStringValue = Self.formattedTimerString(elapsedSeconds: elapsedSeconds, isGIF: isGIF, gifMaxSeconds: gifMaxSeconds)
        if isGIF, let fillWidth = gifProgressWidthConstraint {
            let ratio = max(0, min(1, elapsedSeconds / Double(gifMaxSeconds)))
            fillWidth.constant = hudCardWidth * CGFloat(ratio)
            if elapsedSeconds >= Double(gifMaxSeconds - 8) {
                gifProgressFillView?.layer?.backgroundColor = WeSnapTheme.cancelRed.cgColor
            } else if elapsedSeconds >= Double(gifMaxSeconds - 15) {
                gifProgressFillView?.layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 1.0).cgColor
            } else {
                gifProgressFillView?.layer?.backgroundColor = WeSnapTheme.green.cgColor
            }
        }
    }

    func teardown() {
        borderWindow?.orderOut(nil)
        borderWindow?.close()
        borderWindow = nil
        hudWindow?.orderOut(nil)
        hudWindow?.close()
        hudWindow = nil
        timerLabel = nil
        gifProgressFillView = nil
        gifProgressWidthConstraint = nil
    }

    private static func formattedTimerString(
        elapsedSeconds: TimeInterval,
        isGIF: Bool,
        gifMaxSeconds: Int = ScreenRecordingController.gifMaxDurationSeconds
    ) -> NSAttributedString {
        let elapsed = max(0, Int(elapsedSeconds))
        let primary = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
        let result = NSMutableAttributedString(
            string: primary,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 17.5, weight: .semibold),
                .foregroundColor: WeSnapTheme.textPrimary
            ]
        )
        if isGIF {
            let limit = String(format: " / %02d:%02d", gifMaxSeconds / 60, gifMaxSeconds % 60)
            result.append(NSAttributedString(
                string: limit,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular),
                    .foregroundColor: WeSnapTheme.textSecondary
                ]
            ))
        }
        return result
    }
}

private final class RecordingDragGripView: NSView {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(srgbRed: 0.72, green: 0.75, blue: 0.79, alpha: 1.0).cgColor)
        let dotSize: CGFloat = 2.4
        let colX: [CGFloat] = [1.0, 5.2]
        let rowY: [CGFloat] = [2.0, 6.8, 11.6]
        for x in colX {
            for y in rowY {
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: dotSize, height: dotSize))
            }
        }
    }
}

private final class RecordingPulseDotView: NSView {
    private let haloLayer = CALayer()
    private let dotLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        haloLayer.backgroundColor = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.22, alpha: 0.20).cgColor
        dotLayer.backgroundColor = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.22, alpha: 1.0).cgColor
        layer?.addSublayer(haloLayer)
        layer?.addSublayer(dotLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let haloSize: CGFloat = 20
        haloLayer.frame = CGRect(x: (bounds.width - haloSize) * 0.5, y: (bounds.height - haloSize) * 0.5, width: haloSize, height: haloSize)
        haloLayer.cornerRadius = haloSize * 0.5

        let dotSize: CGFloat = 10
        dotLayer.frame = CGRect(x: (bounds.width - dotSize) * 0.5, y: (bounds.height - dotSize) * 0.5, width: dotSize, height: dotSize)
        dotLayer.cornerRadius = dotSize * 0.5

        if haloLayer.animation(forKey: "wesnap.rec.pulse") == nil {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.35
            anim.duration = 0.9
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            haloLayer.add(anim, forKey: "wesnap.rec.pulse")
        }
    }
}

private final class RecordingHUDButton: NSButton {
    enum Style {
        case primaryGreen
        case secondaryGray
    }

    private let buttonStyle: Style
    private var isHovered = false { didSet { refreshColors() } }
    private var isPressed = false { didSet { refreshColors() } }
    private var trackingRef: NSTrackingArea?

    init(title: String, style: Style, showsStopSquare: Bool, target: AnyObject?, action: Selector) {
        self.buttonStyle = style
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 10
        self.focusRingType = .none

        let fgColor: NSColor = (style == .primaryGreen)
            ? .white
            : NSColor(srgbRed: 0.23, green: 0.25, blue: 0.29, alpha: 1.0)
        let fontWeight: NSFont.Weight = (style == .primaryGreen) ? .semibold : .medium
        self.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: fontWeight),
                .foregroundColor: fgColor
            ]
        )
        if showsStopSquare {
            self.image = Self.makeStopSquareImage()
            self.imagePosition = .imageLeading
            self.imageHugsTitle = true
        }
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        super.mouseDown(with: event)
        isPressed = false
    }

    private func refreshColors() {
        switch buttonStyle {
        case .primaryGreen:
            if isPressed {
                layer?.backgroundColor = NSColor(srgbRed: 0.02, green: 0.61, blue: 0.30, alpha: 1.0).cgColor
            } else if isHovered {
                layer?.backgroundColor = NSColor(srgbRed: 0.024, green: 0.68, blue: 0.34, alpha: 1.0).cgColor
            } else {
                layer?.backgroundColor = WeSnapTheme.green.cgColor
            }
        case .secondaryGray:
            if isPressed {
                layer?.backgroundColor = NSColor(srgbRed: 0.85, green: 0.87, blue: 0.90, alpha: 1.0).cgColor
            } else if isHovered {
                layer?.backgroundColor = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 1.0).cgColor
            } else {
                layer?.backgroundColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1.0).cgColor
            }
        }
    }

    private static func makeStopSquareImage() -> NSImage {
        let size = NSSize(width: 14, height: 12)
        return NSImage(size: size, flipped: false) { _ in
            NSColor.white.setFill()
            let sq = NSRect(x: 0, y: 1, width: 10, height: 10)
            NSBezierPath(roundedRect: sq, xRadius: 2.2, yRadius: 2.2).fill()
            return true
        }
    }
}

private final class RecordingBorderView: NSView {
    private let inset: CGFloat
    private let mosaicRectsNormalized: [CGRect]
    private let overlayAnnotations: [AnnotationItem]

    init(frame: NSRect, inset: CGFloat, mosaicRectsNormalized: [CGRect], overlayAnnotations: [AnnotationItem] = []) {
        self.inset = inset
        self.mosaicRectsNormalized = mosaicRectsNormalized
        self.overlayAnnotations = overlayAnnotations
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let inner = bounds.insetBy(dx: inset, dy: inset)

        ctx.setStrokeColor(WeSnapTheme.green.cgColor)
        ctx.setLineWidth(2.0)
        ctx.stroke(inner.insetBy(dx: -1, dy: -1))

        if !mosaicRectsNormalized.isEmpty {
            ctx.setStrokeColor(WeSnapTheme.green.withAlphaComponent(0.75).cgColor)
            ctx.setFillColor(WeSnapTheme.green.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            for norm in mosaicRectsNormalized {
                let r = CGRect(
                    x: inner.minX + norm.minX * inner.width,
                    y: inner.minY + norm.minY * inner.height,
                    width: norm.width * inner.width,
                    height: norm.height * inner.height
                )
                ctx.fill(r)
                ctx.stroke(r)
            }
            ctx.setLineDash(phase: 0, lengths: [])
        }

        if !overlayAnnotations.isEmpty {
            ctx.saveGState()
            ctx.clip(to: inner)
            ctx.translateBy(x: inner.minX, y: inner.minY)
            AnnotationRenderer.drawAnnotations(
                overlayAnnotations,
                in: ctx,
                viewBounds: CGRect(origin: .zero, size: inner.size),
                pixelatedCache: [:]
            )
            ctx.restoreGState()
        }
    }
}
