import Cocoa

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
        layer?.borderColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.12).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        guard b.width > 4, b.height > 4 else { return }
        let base = NSColor(srgbRed: darkSample ? 0.16 : 0.92, green: darkSample ? 0.16 : 0.92, blue: darkSample ? 0.16 : 0.92, alpha: 1)
        let body = NSColor(srgbRed: darkSample ? 0.23 : 1, green: darkSample ? 0.23 : 1, blue: darkSample ? 0.23 : 1, alpha: 1)
        let side = NSColor(srgbRed: darkSample ? 0.20 : 0.96, green: darkSample ? 0.20 : 0.96, blue: darkSample ? 0.20 : 0.96, alpha: 1)
        let ink = NSColor(srgbRed: darkSample ? 0.88 : 0.24, green: darkSample ? 0.88 : 0.24, blue: darkSample ? 0.88 : 0.24, alpha: 1)
        let muted = NSColor(srgbRed: darkSample ? 0.48 : 0.80, green: darkSample ? 0.48 : 0.80, blue: darkSample ? 0.48 : 0.80, alpha: 1)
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
        rounded(sample.offsetBy(dx: 0, dy: -1), color: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10), radius: 7)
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
