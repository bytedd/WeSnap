import Cocoa

final class PinnedWindow: NSPanel {
    private static var activePins: [PinnedWindow] = []

    private let cgImage: CGImage
    private let scaleFactor: CGFloat
    private let baseSize: NSSize
    private var zoomScale: CGFloat = 1.0
    private let imageView = NSImageView()
    private var dragStartScreenPoint: NSPoint?
    private var dragStartWindowOrigin: NSPoint?

    init(cgImage: CGImage, scaleFactor: CGFloat, screenRect: NSRect) {
        self.cgImage = cgImage
        self.scaleFactor = scaleFactor
        self.baseSize = screenRect.size

        super.init(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = PinnedContentView(frame: NSRect(origin: .zero, size: screenRect.size))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = 4
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1.5
        container.layer?.borderColor = NSColor(calibratedRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.85).cgColor
        container.owner = self

        imageView.frame = container.bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = .scaleAxesIndependently
        imageView.image = NSImage(cgImage: cgImage, size: screenRect.size)
        container.addSubview(imageView)

        self.contentView = container
        Self.activePins.append(self)
    }

    override var canBecomeKey: Bool { true }

    static func pin(cgImage: CGImage, scaleFactor: CGFloat, at screenRect: NSRect) {
        let win = PinnedWindow(cgImage: cgImage, scaleFactor: scaleFactor, screenRect: screenRect)
        win.makeKeyAndOrderFront(nil)
    }

    override func keyDown(with event: NSEvent) {
        super.keyDown(with: event)
    }

    func handleMouseDown(_ event: NSEvent) {
        if event.clickCount == 2 {
            closePin()
            return
        }
        dragStartScreenPoint = NSEvent.mouseLocation
        dragStartWindowOrigin = frame.origin
    }

    func handleMouseDragged(_ event: NSEvent) {
        guard let startMouse = dragStartScreenPoint, let startOrigin = dragStartWindowOrigin else { return }
        let current = NSEvent.mouseLocation
        let newOrigin = NSPoint(
            x: startOrigin.x + (current.x - startMouse.x),
            y: startOrigin.y + (current.y - startMouse.y)
        )
        setFrameOrigin(newOrigin)
    }

    func handleScrollWheel(_ event: NSEvent) {
        // Ignore trackpad inertial momentum so zooming stops cleanly when fingers lift
        guard event.momentumPhase.isEmpty else { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else { return }
        let factor: CGFloat = delta > 0 ? 1.06 : 0.94
        let newZoom = min(4.0, max(0.25, zoomScale * factor))
        guard abs(newZoom - zoomScale) > 0.001 else { return }
        zoomScale = newZoom

        let newSize = NSSize(
            width: max(40, (baseSize.width * zoomScale).rounded()),
            height: max(40, (baseSize.height * zoomScale).rounded())
        )
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let newFrame = NSRect(
            x: center.x - newSize.width / 2,
            y: center.y - newSize.height / 2,
            width: newSize.width,
            height: newSize.height
        )
        setFrame(newFrame, display: true)
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "复制图片", action: #selector(copyImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "保存图片...", action: #selector(saveImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "提取文字 (OCR)", action: #selector(runOCR), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())

        let opacityItem = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, val) in [("100%", 1.0), ("80%", 0.8), ("60%", 0.6), ("40%", 0.4)] {
            let item = NSMenuItem(title: title, action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.representedObject = NSNumber(value: val)
            item.target = self
            item.state = abs(alphaValue - CGFloat(val)) < 0.05 ? .on : .off
            sub.addItem(item)
        }
        opacityItem.submenu = sub
        menu.addItem(opacityItem)

        menu.addItem(withTitle: "重置大小 (100%)", action: #selector(resetZoom), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "关闭贴图", action: #selector(closePin), keyEquivalent: "").target = self
        return menu
    }

    @objc private func copyImage() {
        let copied = ImageExportHelper.copyToClipboard(cgImage, scaleFactor: scaleFactor)
        ToastHUD.show(copied ? "贴图已复制到剪贴板" : "复制失败，请重试")
    }

    @objc private func saveImage() {
        ImageExportHelper.saveWithPanel(cgImage, defaultPrefix: "WeSnap_Pin")
    }

    @objc private func runOCR() {
        OCRResultPanel.show(for: cgImage, scaleFactor: scaleFactor)
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        if let val = sender.representedObject as? NSNumber {
            alphaValue = CGFloat(val.doubleValue)
        }
    }

    @objc private func resetZoom() {
        zoomScale = 1.0
        let center = NSPoint(x: frame.midX, y: frame.midY)
        setFrame(
            NSRect(
                x: center.x - baseSize.width / 2,
                y: center.y - baseSize.height / 2,
                width: baseSize.width,
                height: baseSize.height
            ),
            display: true
        )
    }

    @objc private func closePin() {
        close()
    }

    override func close() {
        super.close()
        Self.activePins.removeAll { $0 === self }
    }

    static func closeAll() {
        let pins = activePins
        activePins.removeAll()
        for pin in pins { pin.close() }
    }
}

private final class PinnedContentView: NSView {
    weak var owner: PinnedWindow?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        owner?.handleMouseDown(event)
    }

    override func mouseDragged(with event: NSEvent) {
        owner?.handleMouseDragged(event)
    }

    override func scrollWheel(with event: NSEvent) {
        owner?.handleScrollWheel(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        return owner?.buildContextMenu()
    }
}
