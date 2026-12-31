import Carbon
import Cocoa

/// Modern macOS System-Settings-style click-to-record shortcut field.
final class ShortcutRecorderView: NSView {
    var onShortcutChanged: ((HotKeyCombo?) -> Void)?

    private(set) var isRecording = false { didSet { refreshUI() } }
    private var currentCombo: HotKeyCombo? = HotKeyManager.shared.currentCombo
    // AppKit's opaque monitor tokens are accessed exclusively on MainActor.
    // The immutable handle allows nonisolated deinit to schedule removal safely.
    private struct MonitorHandle: @unchecked Sendable {
        let token: Any
        @MainActor func remove() { NSEvent.removeMonitor(token) }
    }

    private var localKeyMonitor: MonitorHandle?
    private var localClickMonitor: MonitorHandle?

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
        let handles = [localKeyMonitor, localClickMonitor].compactMap { $0 }
        guard !handles.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { handles.forEach { $0.remove() } }
        } else {
            Task { @MainActor in handles.forEach { $0.remove() } }
        }
    }

    override var acceptsFirstResponder: Bool { !isHidden }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isRecording {
            stopRecording(restorePrevious: true)
        }
        super.viewWillMove(toWindow: newWindow)
    }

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
            return
        }

        if let clickToken = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            guard let self = self, self.isRecording else { return event }
            if event.window === self.window {
                let pt = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(pt) {
                    self.stopRecording(restorePrevious: true)
                }
            } else {
                self.stopRecording(restorePrevious: true)
            }
            return event
        }) {
            localClickMonitor = MonitorHandle(token: clickToken)
        }
    }

    func stopRecording(restorePrevious: Bool) {
        guard isRecording else { return }
        isRecording = false
        if let monitor = localKeyMonitor {
            monitor.remove()
            localKeyMonitor = nil
        }
        if let clickMonitor = localClickMonitor {
            clickMonitor.remove()
            localClickMonitor = nil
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
    }

    private func handleRecordedKeyEvent(_ event: NSEvent) -> NSEvent? {
        if event.isARepeat { return nil }
        let mods = HotKeyCombo.carbonModifiers(from: event.modifierFlags)
        // Bare Esc cancels recording
        if Int(event.keyCode) == kVK_Escape && mods == 0 {
            stopRecording(restorePrevious: true)
            return nil
        }
        // Delete / Backspace without modifiers clears shortcut
        if (Int(event.keyCode) == kVK_Delete || Int(event.keyCode) == kVK_ForwardDelete) && mods == 0 {
            clearClicked()
            return nil
        }

        let keyCode = UInt32(event.keyCode)
        guard HotKeyCombo.isValidShortcut(keyCode: keyCode, modifiers: mods) else {
            NSSound.beep()
            return nil
        }

        if HotKeyCombo.isReservedSystemShortcut(keyCode: keyCode, modifiers: mods) {
            NSSound.beep()
            return nil
        }

        let newCombo = HotKeyCombo(keyCode: keyCode, modifiers: mods)
        stopRecording(restorePrevious: false)
        if HotKeyManager.shared.register(combo: newCombo, persist: true) {
            currentCombo = newCombo
            refreshUI()
            onShortcutChanged?(newCombo)
        } else {
            // HotKeyManager.register already performed atomic rollback to previousCombo.
            NSSound.beep()
            currentCombo = HotKeyManager.shared.currentCombo
            refreshUI()
            onShortcutChanged?(currentCombo)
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
