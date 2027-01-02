import Cocoa

/// Custom light-themed hover tooltip rendered above the `.screenSaver` overlay window
/// after a configurable dwell delay (default 0.7s), since native NSView tooltips do not
/// reliably appear on borderless `.screenSaver` panels.
@MainActor
final class ToolbarHoverTooltipController {
    nonisolated static let defaultDelay: TimeInterval = 0.7

    // These resources are mutated only on MainActor. At deinit, the final
    // snapshot allows cancellation and asynchronous AppKit cleanup without
    // accessing non-Sendable actor state from a nonisolated destructor.
    private struct CleanupState: @unchecked Sendable {
        var pendingWorkItem: DispatchWorkItem?
        var tooltipPanel: NSPanel?
    }

    private var cleanup = CleanupState()
    private weak var hoveredButton: NSView?

    deinit {
        let state = cleanup
        state.pendingWorkItem?.cancel()
        if state.tooltipPanel != nil {
            Task { @MainActor in
                state.tooltipPanel?.orderOut(nil)
                state.tooltipPanel?.close()
            }
        }
    }

    func buttonDidEnter(_ button: NSView, title: String, detail: String, delay: TimeInterval = ToolbarHoverTooltipController.defaultDelay) {
        cancelAndHide()
        hoveredButton = button
        let work = DispatchWorkItem { [weak self, weak button] in
            MainActor.assumeIsolated {
                guard let self = self, let btn = button, self.hoveredButton === btn,
                      !btn.isHiddenOrHasHiddenAncestor, let win = btn.window, win.isVisible else { return }
                self.showTooltip(for: btn, in: win, title: title, detail: detail)
            }
        }
        cleanup.pendingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func buttonDidExit(_ button: NSView) {
        if hoveredButton === button {
            cancelAndHide()
        }
    }

    func cancelAndHide() {
        cleanup.pendingWorkItem?.cancel()
        cleanup.pendingWorkItem = nil
        hoveredButton = nil
        if let panel = cleanup.tooltipPanel {
            panel.orderOut(nil)
            panel.close()
            cleanup.tooltipPanel = nil
        }
    }

    private func showTooltip(for button: NSView, in hostWindow: NSWindow, title: String, detail: String) {
        let btnInWindow = button.convert(button.bounds, to: nil)
        let btnInScreen = hostWindow.convertToScreen(btnInWindow)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLbl.textColor = WeSnapTheme.textPrimary
        titleLbl.sizeToFit()

        let detailLbl = NSTextField(labelWithString: detail)
        detailLbl.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        detailLbl.textColor = WeSnapTheme.textSecondary
        detailLbl.sizeToFit()

        let padX: CGFloat = 11
        let padY: CGFloat = 7
        let spacing: CGFloat = detail.isEmpty ? 0 : 2
        let contentW = max(titleLbl.frame.width, detailLbl.frame.width)
        let contentH = titleLbl.frame.height + (detail.isEmpty ? 0 : (spacing + detailLbl.frame.height))
        let panelW = ceil(contentW + padX * 2)
        let panelH = ceil(contentH + padY * 2)

        let screenFrame = hostWindow.screen?.frame ?? ScreenCaptureEngine.activeScreenFrame()
        let gap: CGFloat = 8
        var x = btnInScreen.midX - panelW / 2
        x = max(screenFrame.minX + 8, min(x, screenFrame.maxX - panelW - 8))
        var y = btnInScreen.maxY + gap
        if y + panelH > screenFrame.maxY - 8 {
            y = max(screenFrame.minY + 8, btnInScreen.minY - panelH - gap)
        }

        let panel = NSPanel(
            contentRect: NSRect(x: x.rounded(), y: y.rounded(), width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.appearance = WeSnapTheme.lightAppearance
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: panelW, height: panelH))
        WeSnapTheme.applyFloatingCardStyle(to: container, cornerRadius: 8, withShadow: false)

        if detail.isEmpty {
            titleLbl.frame = NSRect(x: padX, y: padY, width: titleLbl.frame.width, height: titleLbl.frame.height)
            container.addSubview(titleLbl)
        } else {
            detailLbl.frame = NSRect(x: padX, y: padY, width: detailLbl.frame.width, height: detailLbl.frame.height)
            titleLbl.frame = NSRect(x: padX, y: padY + detailLbl.frame.height + spacing, width: titleLbl.frame.width, height: titleLbl.frame.height)
            container.addSubview(titleLbl)
            container.addSubview(detailLbl)
        }

        panel.contentView = container
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        cleanup.tooltipPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1.0
        }
    }
}

/// Hoverable icon button matching macOS WeChat's clean light toolbar feel.
final class ToolbarIconButton: NSButton {
    var isToolActive: Bool = false { didSet { refreshBackground() } }
    var isMenuOpen: Bool = false { didSet { refreshBackground() } }
    var isPrimaryAction: Bool = false { didSet { refreshBackground() } }
    var isCancelAction: Bool = false { didSet { refreshBackground() } }
    var showsStatusIndicator: Bool = false { didSet { refreshBackground() } }
    var hoverTitle: String = ""
    var hoverDetail: String = ""
    var onHoverChange: ((NSButton, Bool, String, String) -> Void)?
    private var isHovered: Bool = false { didSet { refreshBackground() } }
    private var trackingAreaRef: NSTrackingArea?
    private let statusDot = CALayer()

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            refreshBackground()
        }
    }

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
        onHoverChange?(self, true, hoverTitle, hoverDetail)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(self, false, hoverTitle, hoverDetail)
    }

    override func mouseDown(with event: NSEvent) {
        onHoverChange?(self, false, hoverTitle, hoverDetail)
        super.mouseDown(with: event)
    }

    override func layout() {
        super.layout()
        statusDot.frame = CGRect(x: bounds.maxX - 8, y: bounds.maxY - 9, width: 5, height: 5)
    }

    private func refreshBackground() {
        if isPrimaryAction {
            layer?.backgroundColor = (isHovered && isEnabled ? WeSnapTheme.greenText : WeSnapTheme.primaryActionGreen).cgColor
        } else if isToolActive || isMenuOpen {
            layer?.backgroundColor = WeSnapTheme.green.withAlphaComponent(0.14).cgColor
        } else if isHovered && isEnabled {
            layer?.backgroundColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.065).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        if isCancelAction {
            contentTintColor = isHovered && isEnabled ? WeSnapTheme.cancelRed : WeSnapTheme.textPrimary
        }
        if showsStatusIndicator {
            if statusDot.superlayer == nil { layer?.addSublayer(statusDot) }
            statusDot.cornerRadius = 2.5
            statusDot.backgroundColor = WeSnapTheme.textPrimary.cgColor
            statusDot.isHidden = false
            needsLayout = true
        } else {
            statusDot.isHidden = true
        }
    }
}

/// Hoverable 6-dot drag handle on the leading edge of the floating screenshot toolbar.
final class ToolbarDragGripView: NSImageView {
    var hoverTitle: String = ""
    var hoverDetail: String = ""
    var onHoverChange: ((NSView, Bool, String, String) -> Void)?
    private var isHovered: Bool = false { didSet { refreshAppearance() } }
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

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
        onHoverChange?(self, true, hoverTitle, hoverDetail)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(self, false, hoverTitle, hoverDetail)
    }

    func resetHoverState() {
        isHovered = false
    }

    private func refreshAppearance() {
        contentTintColor = isHovered ? WeSnapTheme.textPrimary : WeSnapTheme.textSecondary
        layer?.backgroundColor = isHovered
            ? NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.065).cgColor
            : NSColor.clear.cgColor
    }
}

/// Hoverable emoji picker button with crisp active border feedback.
final class ToolbarEmojiButton: NSButton {
    var isEmojiSelected: Bool = false { didSet { refreshAppearance() } }
    var onMouseMoved: ((NSEvent) -> Void)?
    private var isHovered: Bool = false { didSet { refreshAppearance() } }
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onMouseMoved?(event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onMouseMoved?(event)
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?(event)
    }

    func refreshAppearance() {
        if isEmojiSelected {
            layer?.backgroundColor = WeSnapTheme.green.withAlphaComponent(0.16).cgColor
            layer?.borderWidth = 1.5
            layer?.borderColor = WeSnapTheme.green.cgColor
        } else if isHovered {
            layer?.backgroundColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.065).cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }
}
