import Cocoa

/// Modern macOS System-Settings-style click-to-record shortcut field.
final class ShortcutRecorderView: NSView {
    var onShortcutChanged: ((HotKeyCombo?) -> Void)?

    private(set) var isRecording = false { didSet { refreshUI() } }
    private var currentCombo: HotKeyCombo? = HotKeyManager.shared.currentCombo
    // AppKit's opaque monitor token is accessed exclusively on MainActor.
    // The immutable handle allows nonisolated deinit to schedule its removal.
    private struct MonitorHandle: @unchecked Sendable {
        let token: Any
        @MainActor func remove() { NSEvent.removeMonitor(token) }
    }

    private var localKeyMonitor: MonitorHandle?

    private let label = NSTextField(labelWithString: "")
    private let clearBtn = NSButton(frame: .zero)
    private var labelTrailingConstraint: NSLayoutConstraint!
    private let weChatGreen = WeSnapTheme.green

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = WeSnapTheme.lightAppearance
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1.0

        label.alignment = .center
        label.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        clearBtn.isBordered = false
        clearBtn.title = ""
        clearBtn.toolTip = "清除快捷键"
        clearBtn.target = self
        clearBtn.action = #selector(clearClicked)
        if let img = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清除") {
            clearBtn.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        }
        clearBtn.contentTintColor = NSColor(calibratedWhite: 0.58, alpha: 1.0)
        clearBtn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clearBtn)

        labelTrailingConstraint = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            labelTrailingConstraint,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            clearBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            clearBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 16),
            clearBtn.heightAnchor.constraint(equalToConstant: 16)
        ])

        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let monitor = localKeyMonitor {
            if Thread.isMainThread {
                MainActor.assumeIsolated { monitor.remove() }
            } else {
                Task { @MainActor in monitor.remove() }
            }
        }
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            stopRecording(restorePrevious: true)
        }
        return super.resignFirstResponder()
    }

    func setCombo(_ combo: HotKeyCombo?) {
        currentCombo = combo
        if isRecording {
            stopRecording(restorePrevious: false)
        } else {
            refreshUI()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopRecording(restorePrevious: true)
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard !isRecording else { return }
        isRecording = true
        window?.makeFirstResponder(self)
        HotKeyManager.shared.suspendForRecording()

        if let token = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self = self, self.isRecording else { return event }
            return self.handleRecordedKeyEvent(event)
        }) {
            localKeyMonitor = MonitorHandle(token: token)
        } else {
            stopRecording(restorePrevious: true)
        }
    }

    func stopRecording(restorePrevious: Bool) {
        guard isRecording else { return }
        isRecording = false
        if let monitor = localKeyMonitor {
            monitor.remove()
            localKeyMonitor = nil
        }
        if restorePrevious {
            HotKeyManager.shared.resumeAfterRecording()
        }
        refreshUI()
    }

    @objc private func clearClicked() {
        stopRecording(restorePrevious: false)
        HotKeyManager.shared.clearShortcut()
        currentCombo = nil
        refreshUI()
        onShortcutChanged?(nil)
        ToastHUD.show("已清除截图快捷键")
    }

    private func handleRecordedKeyEvent(_ event: NSEvent) -> NSEvent? {
        if event.isARepeat { return nil }
        let mods = HotKeyCombo.carbonModifiers(from: event.modifierFlags)
        // Bare Esc cancels recording
        if event.keyCode == 53 && mods == 0 {
            stopRecording(restorePrevious: true)
            return nil
        }
        // Delete / Backspace without modifiers clears shortcut
        if (event.keyCode == 51 || event.keyCode == 117) && mods == 0 {
            clearClicked()
            return nil
        }

        let keyCode = UInt32(event.keyCode)
        guard HotKeyCombo.isValidShortcut(keyCode: keyCode, modifiers: mods) else {
            NSSound.beep()
            ToastHUD.show("请搭配 ⌘ / ⌃ / ⌥ 修饰键或使用 F1–F12")
            return nil
        }

        if HotKeyCombo.isReservedSystemShortcut(keyCode: keyCode, modifiers: mods) {
            NSSound.beep()
            ToastHUD.show("请勿使用系统基础快捷键（如 ⌘C / ⌘V / ⌘Q），建议增加 ⌃ 或 ⌥ 修饰键", duration: 2.4)
            return nil
        }

        let newCombo = HotKeyCombo(keyCode: keyCode, modifiers: mods)
        stopRecording(restorePrevious: false)
        if HotKeyManager.shared.register(combo: newCombo, persist: true) {
            currentCombo = newCombo
            refreshUI()
            onShortcutChanged?(newCombo)
            ToastHUD.show("截图快捷键已设为 \(newCombo.displayString)")
        } else {
            HotKeyManager.shared.resumeAfterRecording()
            refreshUI()
            ToastHUD.show("快捷键 \(newCombo.displayString) 已被其他应用占用")
        }
        return nil
    }

    private func refreshUI() {
        if isRecording {
            label.stringValue = "请按下快捷键..."
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            label.textColor = weChatGreen
            clearBtn.isHidden = true
            labelTrailingConstraint.constant = -10
            layer?.backgroundColor = weChatGreen.withAlphaComponent(0.08).cgColor
            layer?.borderColor = weChatGreen.cgColor
            layer?.borderWidth = 1.5
        } else if let combo = currentCombo {
            label.stringValue = combo.displayString
            label.font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .semibold)
            label.textColor = NSColor(calibratedWhite: 0.16, alpha: 1.0)
            clearBtn.isHidden = false
            labelTrailingConstraint.constant = -26
            layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1.0).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.14).cgColor
            layer?.borderWidth = 1.0
        } else {
            label.stringValue = "未设置"
            label.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            label.textColor = NSColor(calibratedWhite: 0.55, alpha: 1.0)
            clearBtn.isHidden = true
            labelTrailingConstraint.constant = -10
            layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1.0).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.12).cgColor
            layer?.borderWidth = 1.0
        }
    }
}

/// Preview uses the production renderer on a synthetic, local desktop sample.
/// The real selected anchor, font, stroke, color, size and opacity are visible.
final class WatermarkPreviewView: NSView {
    var config: WatermarkConfig = .default {
        didSet { if oldValue != config { needsDisplay = true } }
    }
    var darkSample = false {
        didSet { if oldValue != darkSample { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor(calibratedWhite: 0, alpha: 0.12).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        guard b.width > 4, b.height > 4 else { return }
        let base = NSColor(calibratedWhite: darkSample ? 0.16 : 0.92, alpha: 1)
        let body = NSColor(calibratedWhite: darkSample ? 0.23 : 1, alpha: 1)
        let side = NSColor(calibratedWhite: darkSample ? 0.20 : 0.96, alpha: 1)
        let ink = NSColor(calibratedWhite: darkSample ? 0.88 : 0.24, alpha: 1)
        let muted = NSColor(calibratedWhite: darkSample ? 0.48 : 0.80, alpha: 1)
        ctx.setFillColor(base.cgColor)
        ctx.fill(b)

        func rounded(_ rect: CGRect, color: NSColor, radius: CGFloat = 3) {
            guard rect.width > 0, rect.height > 0 else { return }
            ctx.setFillColor(color.cgColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }

        let sample = b.insetBy(dx: 13, dy: 12)
        guard sample.width > 30, sample.height > 24 else { return }
        rounded(sample.offsetBy(dx: 0, dy: -1), color: NSColor(calibratedWhite: 0, alpha: 0.10), radius: 7)
        rounded(sample, color: body, radius: 7)
        let barH: CGFloat = 18
        let titleBar = CGRect(x: sample.minX, y: sample.maxY - barH, width: sample.width, height: barH)
        rounded(titleBar, color: side, radius: 5)
        for i in 0..<3 {
            rounded(CGRect(x: titleBar.minX + 7 + CGFloat(i) * 7, y: titleBar.midY - 2, width: 4, height: 4),
                    color: muted, radius: 2)
        }
        let sidebarW = sample.width * 0.27
        let sidebar = CGRect(x: sample.minX, y: sample.minY, width: sidebarW, height: sample.height - barH)
        rounded(sidebar, color: side)
        for i in 0..<4 {
            let y = sidebar.maxY - 13 - CGFloat(i) * 10
            rounded(CGRect(x: sidebar.minX + 8, y: y, width: max(4, sidebar.width - 16), height: 3),
                    color: i == 1 ? WeSnapTheme.green.withAlphaComponent(0.45) : muted)
        }
        let title = "项目概览" as NSString
        title.draw(at: CGPoint(x: sidebar.maxX + 10, y: sample.maxY - 40),
                   withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: ink])
        let contentX = sidebar.maxX + 10
        let contentW = max(6, sample.maxX - contentX - 11)
        for (i, factor) in [CGFloat(1), 0.76, 0.9].enumerated() {
            rounded(CGRect(x: contentX, y: sample.maxY - 49 - CGFloat(i) * 9,
                           width: contentW * factor, height: 4), color: muted.withAlphaComponent(0.7))
        }
        for (idx, height) in [CGFloat(7), 13, 10, 19, 15].enumerated() {
            rounded(CGRect(x: contentX + CGFloat(idx) * 13, y: sample.minY + 9, width: 9, height: height),
                    color: WeSnapTheme.green.withAlphaComponent(0.25))
        }

        if WatermarkRenderer.hasRenderableContent(for: config) {
            ctx.saveGState()
            ctx.clip(to: b)
            WatermarkRenderer.draw(config: config, override: nil, in: ctx, canvasRect: b)
            ctx.restoreGState()
        } else {
            let message = config.kind == .image ? "请选择水印图片" : "请输入水印内容"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: ink
            ]
            let sz = (message as NSString).size(withAttributes: attrs)
            let hint = CGRect(x: b.midX - sz.width / 2 - 8, y: b.midY - sz.height / 2 - 4,
                              width: sz.width + 16, height: sz.height + 8)
            rounded(hint, color: body.withAlphaComponent(0.96), radius: 5)
            (message as NSString).draw(at: CGPoint(x: hint.minX + 8, y: hint.minY + 4), withAttributes: attrs)
        }
    }
}
