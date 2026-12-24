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

/// Live split-background preview for all watermark kinds (text, emoji & image)
/// on left pure-white and right dark-charcoal halves so users immediately verify contrast and sizing.
final class WatermarkPreviewView: NSView {
    var config: WatermarkConfig = .default {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.14).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        let halfW = floor(b.width * 0.5)

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: halfW, height: b.height))

        ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.14, blue: 0.16, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: halfW, y: 0, width: b.width - halfW, height: b.height))

        ctx.setFillColor(NSColor(calibratedWhite: 0.5, alpha: 0.22).cgColor)
        ctx.fill(CGRect(x: halfW, y: 0, width: 1, height: b.height))

        let lightTagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 0.85)
        ]
        let darkTagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.72, alpha: 0.78)
        ]
        ("浅色背景" as NSString).draw(at: NSPoint(x: 6, y: 3), withAttributes: lightTagAttrs)
        let darkTag = "深色背景" as NSString
        let darkTagSz = darkTag.size(withAttributes: darkTagAttrs)
        darkTag.draw(at: NSPoint(x: b.width - darkTagSz.width - 6, y: 3), withAttributes: darkTagAttrs)

        if config.kind == .image && config.imagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let hint = "请选择水印图片以预览效果" as NSString
            let hintAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor(calibratedWhite: 0.52, alpha: 0.92)
            ]
            let hSz = hint.size(withAttributes: hintAttrs)
            let pillRect = CGRect(x: (b.width - hSz.width) * 0.5 - 10, y: (b.height - hSz.height) * 0.5 - 4, width: hSz.width + 20, height: hSz.height + 8)
            ctx.saveGState()
            ctx.setFillColor(NSColor(calibratedWhite: 0.97, alpha: 0.92).cgColor)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            hint.draw(at: NSPoint(x: (b.width - hSz.width) * 0.5, y: (b.height - hSz.height) * 0.5), withAttributes: hintAttrs)
            return
        }

        var previewCfg = config
        previewCfg.defaultPosition = .center
        let natural = WatermarkRenderer.intrinsicSize(for: previewCfg, scaleMultiplier: 1.0)
        let availW = max(20, b.width - 20)
        let availH = max(20, b.height - 14)
        let scale = min(1.0, min(availW / max(1, natural.width), availH / max(1, natural.height)))
        let override = WatermarkSessionOverride(customCenterNormalized: CGPoint(x: 0.5, y: 0.54), scaleMultiplier: scale)
        WatermarkRenderer.draw(config: previewCfg, override: override, in: ctx, canvasRect: b, allowPreviewPlaceholder: true)
    }
}

/// Unified WeChat-style light Settings & Control Panel window with 2 tabs (`通用设置` / `水印与录制`)
/// and a bottom-right `退出 WeSnap` button for convenient exit when the menu bar icon is hidden.
