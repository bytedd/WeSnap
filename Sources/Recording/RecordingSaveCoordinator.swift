import Cocoa

/// Encapsulates recording save-panel creation (with compression preset accessory) and floating modal alerts.
@MainActor
enum RecordingSaveCoordinator {
    static let alertWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
    static let panelWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    static func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.window.level = alertWindowLevel
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    static func presentInterruptionNotice(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "继续保存")
        alert.window.level = alertWindowLevel
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    static func askKeepPartialGIF(writeFailure: String, frameCount: Int) -> Bool {
        let notice = NSAlert()
        notice.messageText = "GIF 录制写入曾中断"
        notice.informativeText = "\(writeFailure)\n\n已完整写入的 \(frameCount) 帧仍可能导出；损坏的尾部将被丢弃。"
        notice.alertStyle = .warning
        notice.addButton(withTitle: "尝试保留并保存")
        notice.addButton(withTitle: "放弃")
        notice.window.level = alertWindowLevel
        NSApp.activate(ignoringOtherApps: true)
        return notice.runModal() == .alertFirstButtonReturn
    }

    static func askRetrySaveAfterFailure(title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "\(detail)\n\n原始录制内容已保留，是否重新选择保存位置？"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "重新保存")
        alert.addButton(withTitle: "放弃")
        alert.window.level = alertWindowLevel
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func makeSavePanelWithCompression(format: RecordingFormat) -> (NSSavePanel, NSSegmentedControl) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd_HHmmss"

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "WeSnap_\(formatter.string(from: Date())).\(format.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.level = panelWindowLevel

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 42))
        accessory.appearance = WeSnapTheme.lightAppearance

        let label = NSTextField(labelWithString: "压缩比例：")
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = WeSnapTheme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false

        let seg = NSSegmentedControl(
            labels: ExportCompressionPreset.allCases.map { $0.title },
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        seg.selectedSegment = ExportCompressionPreset.original.rawValue
        seg.controlSize = .regular
        seg.translatesAutoresizingMaskIntoConstraints = false

        accessory.addSubview(label)
        accessory.addSubview(seg)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            seg.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            seg.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            seg.trailingAnchor.constraint(lessThanOrEqualTo: accessory.trailingAnchor, constant: -12)
        ])

        panel.accessoryView = accessory
        return (panel, seg)
    }
}
