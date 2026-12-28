import Cocoa
import CoreImage

enum WatermarkKind: String, Codable, CaseIterable {
    case text
    case emoji
    case image
}

enum WatermarkPosition: String, Codable, CaseIterable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft
    case center

    var displayName: String {
        switch self {
        case .bottomRight: return "右下角（默认）"
        case .bottomLeft: return "左下角"
        case .topRight: return "右上角"
        case .topLeft: return "左上角"
        case .center: return "正中央"
        }
    }
}

/// Persistent user configuration for watermarks. All format toggles default to `false`.
struct WatermarkConfig: Codable, Equatable {
    var enabledForScreenshot: Bool = false
    var enabledForGIF: Bool = false
    var enabledForVideo: Bool = false

    var isAnyEnabled: Bool {
        enabledForScreenshot || enabledForGIF || enabledForVideo
    }

    var kind: WatermarkKind = .text

    // Text watermark properties
    var text: String = "WeSnap"
    var fontName: String = "PingFang SC"
    var fontSize: CGFloat = 20
    var textColorHex: String = "#FFFFFF"
    var strokeEnabled: Bool = true
    var strokeColorHex: String = "#1F2329"
    var strokeWidth: CGFloat = 2.0

    // Emoji watermark properties
    var emoji: String = "✨"
    var emojiSize: CGFloat = 44

    // Image watermark properties
    var imagePath: String = ""
    var imageMaxDimension: CGFloat = 96

    // Shared appearance
    var opacity: CGFloat = 0.78
    var defaultPosition: WatermarkPosition = .bottomRight

    static let `default` = WatermarkConfig()

    init(
        enabledForScreenshot: Bool = false,
        enabledForGIF: Bool = false,
        enabledForVideo: Bool = false,
        kind: WatermarkKind = .text,
        text: String = "WeSnap",
        fontName: String = "PingFang SC",
        fontSize: CGFloat = 20,
        textColorHex: String = "#FFFFFF",
        strokeEnabled: Bool = true,
        strokeColorHex: String = "#1F2329",
        strokeWidth: CGFloat = 2.0,
        emoji: String = "✨",
        emojiSize: CGFloat = 44,
        imagePath: String = "",
        imageMaxDimension: CGFloat = 96,
        opacity: CGFloat = 0.78,
        defaultPosition: WatermarkPosition = .bottomRight
    ) {
        self.enabledForScreenshot = enabledForScreenshot
        self.enabledForGIF = enabledForGIF
        self.enabledForVideo = enabledForVideo
        self.kind = kind
        self.text = text
        self.fontName = fontName
        self.fontSize = fontSize
        self.textColorHex = textColorHex
        self.strokeEnabled = strokeEnabled
        self.strokeColorHex = strokeColorHex
        self.strokeWidth = strokeWidth
        self.emoji = emoji
        self.emojiSize = emojiSize
        self.imagePath = imagePath
        self.imageMaxDimension = imageMaxDimension
        self.opacity = opacity
        self.defaultPosition = defaultPosition
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatermarkConfig.default
        enabledForScreenshot = Self.decodeField(Bool.self, from: c, key: .enabledForScreenshot, fallback: d.enabledForScreenshot)
        enabledForGIF = Self.decodeField(Bool.self, from: c, key: .enabledForGIF, fallback: d.enabledForGIF)
        enabledForVideo = Self.decodeField(Bool.self, from: c, key: .enabledForVideo, fallback: d.enabledForVideo)
        kind = Self.decodeField(WatermarkKind.self, from: c, key: .kind, fallback: d.kind)
        text = Self.decodeField(String.self, from: c, key: .text, fallback: d.text)
        fontName = Self.decodeField(String.self, from: c, key: .fontName, fallback: d.fontName)
        fontSize = Self.decodeField(CGFloat.self, from: c, key: .fontSize, fallback: d.fontSize)
        textColorHex = Self.decodeField(String.self, from: c, key: .textColorHex, fallback: d.textColorHex)
        strokeEnabled = Self.decodeField(Bool.self, from: c, key: .strokeEnabled, fallback: d.strokeEnabled)
        strokeColorHex = Self.decodeField(String.self, from: c, key: .strokeColorHex, fallback: d.strokeColorHex)
        strokeWidth = Self.decodeField(CGFloat.self, from: c, key: .strokeWidth, fallback: d.strokeWidth)
        emoji = Self.decodeField(String.self, from: c, key: .emoji, fallback: d.emoji)
        emojiSize = Self.decodeField(CGFloat.self, from: c, key: .emojiSize, fallback: d.emojiSize)
        imagePath = Self.decodeField(String.self, from: c, key: .imagePath, fallback: d.imagePath)
        imageMaxDimension = Self.decodeField(CGFloat.self, from: c, key: .imageMaxDimension, fallback: d.imageMaxDimension)
        opacity = Self.decodeField(CGFloat.self, from: c, key: .opacity, fallback: d.opacity)
        defaultPosition = Self.decodeField(WatermarkPosition.self, from: c, key: .defaultPosition, fallback: d.defaultPosition)
        normalizeDecodedValues()
    }

    /// Decode a single field in isolation so an unknown enum or wrong value type does not
    /// discard all other valid user settings.
    private static func decodeField<K: CodingKey, T: Decodable>(
        _ type: T.Type,
        from container: KeyedDecodingContainer<K>,
        key: K,
        fallback: T
    ) -> T {
        (try? container.decode(T.self, forKey: key)) ?? fallback
    }

    private mutating func normalizeDecodedValues() {
        let d = WatermarkConfig.default
        fontName = fontName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? d.fontName : fontName
        textColorHex = Self.color(fromHex: textColorHex) == nil ? d.textColorHex : textColorHex
        strokeColorHex = Self.color(fromHex: strokeColorHex) == nil ? d.strokeColorHex : strokeColorHex
        fontSize = Self.clamped(fontSize, to: 12...64, fallback: d.fontSize)
        emojiSize = Self.clamped(emojiSize, to: 20...140, fallback: d.emojiSize)
        imageMaxDimension = Self.clamped(imageMaxDimension, to: 32...240, fallback: d.imageMaxDimension)
        strokeWidth = Self.clamped(strokeWidth, to: 0.5...8.0, fallback: d.strokeWidth)
        opacity = Self.clamped(opacity, to: 0.15...1.0, fallback: d.opacity)
    }

    private static func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>, fallback: CGFloat) -> CGFloat {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static let presetFonts: [(label: String, name: String)] = [
        ("苹方（PingFang SC）", "PingFang SC"),
        ("系统无衬线", ".AppleSystemUIFont"),
        ("等宽代码（Menlo）", "Menlo"),
        ("经典西文（Helvetica Neue）", "Helvetica Neue"),
        ("宋体（Songti SC）", "Songti SC"),
        ("楷体（Kaiti SC）", "Kaiti SC")
    ]

    static let presetEmojis: [String] = ["✨", "🔥", "📌", "©️", "🔒", "🚀", "💡", "🐾"]

    var textColor: NSColor {
        Self.color(fromHex: textColorHex) ?? .white
    }

    var strokeColor: NSColor {
        Self.color(fromHex: strokeColorHex) ?? NSColor(srgbRed: 0x1F / 255.0, green: 0x23 / 255.0, blue: 0x29 / 255.0, alpha: 1.0)
    }

    var clampedStrokeWidth: CGFloat {
        max(0.5, min(8.0, strokeWidth))
    }

    func resolvedFont(scaleMultiplier: CGFloat = 1.0) -> NSFont {
        // No hard readability floor here: a large intrinsic watermark may legitimately be
        // shrunk to fit a tiny canvas, and a floor would make the final glyphs overflow.
        let size = max(0.1, min(180, fontSize * scaleMultiplier))
        if fontName == ".AppleSystemUIFont" {
            return NSFont.systemFont(ofSize: size, weight: .semibold)
        }
        return NSFont(name: fontName, size: size) ?? NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    static func hexString(from color: NSColor) -> String {
        guard let srgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) else {
            return "#FFFFFF"
        }
        let r = Int((srgb.redComponent * 255).rounded())
        let g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    static func color(fromHex hex: String) -> NSColor? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard clean.count == 6, let val = UInt32(clean, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

/// Ephemeral per-capture/per-recording watermark placement & scale override.
/// Strictly isolated from `AppSettings.shared.watermarkConfig` so dragging in the capture overlay never mutates defaults.
struct WatermarkSessionOverride: Equatable {
    /// Normalized center (0...1, 0...1) inside the active selection/recording rect (AppKit bottom-left origin).
    var customCenterNormalized: CGPoint? = nil
    /// Multiplier applied on top of configured size (0.35...4.0), used for drag-resizing emoji/image/text in-session.
    var scaleMultiplier: CGFloat = 1.0
    /// Legacy session flag retained for tests/callers; output always obeys the configured format switch.
    var forceEnabledForSession: Bool = false

    mutating func clampScale() {
        scaleMultiplier = max(0.35, min(4.0, scaleMultiplier))
    }
}

enum WatermarkHitPart: Equatable {
    case body
    case cornerHandle(index: Int) // 0: TL, 1: TR, 2: BR, 3: BL
}

final class WatermarkRenderer {
    private static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private final class ImageCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var path: String?
        private var mtime: Date?
        private var fileSize: Int64?
        private var image: CGImage?

        func get(path: String, mtime: Date?, fileSize: Int64?) -> CGImage? {
            lock.withLock {
                if self.path == path && self.mtime == mtime && self.fileSize == fileSize {
                    return image
                }
                return nil
            }
        }

        func set(path: String, mtime: Date?, fileSize: Int64?, image: CGImage) {
            lock.withLock {
                self.path = path
                self.mtime = mtime
                self.fileSize = fileSize
                self.image = image
            }
        }

        func invalidate() {
            lock.withLock {
                self.path = nil
                self.mtime = nil
                self.fileSize = nil
                self.image = nil
            }
        }
    }

    private static let imageCache = ImageCacheBox()

    static func loadWatermarkCGImage(path: String) -> CGImage? {
        guard !path.isEmpty else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let mtime = attrs?[.modificationDate] as? Date
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value

        if let cached = imageCache.get(path: path, mtime: mtime, fileSize: fileSize) {
            return cached
        }

        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path) as CFURL
        let loadedCG: CGImage? = {
            if let src = CGImageSourceCreateWithURL(url, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
                if orientation != 1 {
                    let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                    let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                    let maxPixelSize = max(1, max(pixelWidth, pixelHeight))
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                    ]
                    if let oriented = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
                        return oriented
                    }
                } else if let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    return cg
                }
            }
            guard let nsImage = NSImage(contentsOfFile: path) else { return nil }
            var rect = CGRect(origin: .zero, size: nsImage.size)
            return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }()
        guard let cg = loadedCG else { return nil }

        imageCache.set(path: path, mtime: mtime, fileSize: fileSize, image: cg)
        return cg
    }

    static func invalidateImageCache() {
        imageCache.invalidate()
    }

    /// Whether the currently selected watermark has real content, independent of format flags.
    /// A settings preview may use sample artwork; an actual capture must not.
    static func hasRenderableContent(for config: WatermarkConfig) -> Bool {
        switch config.kind {
        case .text:
            return !config.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .emoji:
            return !config.emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .image:
            guard let image = loadWatermarkCGImage(path: config.imagePath) else { return false }
            return image.width > 0 && image.height > 0
        }
    }

    /// Computes the natural size of the watermark in logical points before canvas clamping.
    static func intrinsicSize(for config: WatermarkConfig, scaleMultiplier: CGFloat = 1.0) -> CGSize {
        let clampedScale = max(0.35, min(4.0, scaleMultiplier))
        switch config.kind {
        case .text:
            let content = config.text.isEmpty ? "WeSnap" : config.text
            let attrs: [NSAttributedString.Key: Any] = [.font: config.resolvedFont(scaleMultiplier: clampedScale)]
            let sz = (content as NSString).size(withAttributes: attrs)
            let strokePad = config.strokeEnabled ? ceil(config.clampedStrokeWidth * clampedScale) * 2.0 : 0.0
            return CGSize(width: ceil(sz.width) + 8 + strokePad, height: ceil(sz.height) + 4 + strokePad)

        case .emoji:
            let content = config.emoji.isEmpty ? "✨" : config.emoji
            let fontSize = max(0.1, min(260, config.emojiSize * clampedScale))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize)]
            let sz = (content as NSString).size(withAttributes: attrs)
            let side = max(ceil(sz.width), ceil(sz.height))
            return CGSize(width: max(20, side + 4), height: max(20, side + 4))

        case .image:
            let maxDim = max(24, min(480, config.imageMaxDimension * clampedScale))
            if let cg = loadWatermarkCGImage(path: config.imagePath), cg.width > 0, cg.height > 0 {
                let aspect = CGFloat(cg.width) / CGFloat(cg.height)
                if aspect >= 1.0 {
                    return CGSize(width: maxDim, height: max(16, (maxDim / aspect).rounded()))
                } else {
                    return CGSize(width: max(16, (maxDim * aspect).rounded()), height: maxDim)
                }
            }
            return CGSize(width: maxDim * 0.8, height: maxDim * 0.45)
        }
    }

    /// Resolves the watermark's rect inside `canvasRect` (AppKit bottom-left origin).
    static func resolvedRect(
        for config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        in canvasRect: CGRect
    ) -> CGRect {
        let scale = override?.scaleMultiplier ?? 1.0
        var size = intrinsicSize(for: config, scaleMultiplier: scale)

        // Never exceed 90% of the canvas
        let maxW = max(1, min(canvasRect.width, canvasRect.width * 0.9))
        let maxH = max(1, min(canvasRect.height, canvasRect.height * 0.9))
        if size.width > maxW || size.height > maxH {
            let ratio = min(maxW / max(1, size.width), maxH / max(1, size.height))
            size = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
        }

        let margin: CGFloat = min(14, max(6, min(canvasRect.width, canvasRect.height) * 0.03))
        var origin: CGPoint

        if let norm = override?.customCenterNormalized {
            let cx = canvasRect.minX + norm.x * canvasRect.width
            let cy = canvasRect.minY + norm.y * canvasRect.height
            origin = CGPoint(x: cx - size.width * 0.5, y: cy - size.height * 0.5)
        } else {
            switch config.defaultPosition {
            case .bottomRight:
                origin = CGPoint(x: canvasRect.maxX - size.width - margin, y: canvasRect.minY + margin)
            case .bottomLeft:
                origin = CGPoint(x: canvasRect.minX + margin, y: canvasRect.minY + margin)
            case .topRight:
                origin = CGPoint(x: canvasRect.maxX - size.width - margin, y: canvasRect.maxY - size.height - margin)
            case .topLeft:
                origin = CGPoint(x: canvasRect.minX + margin, y: canvasRect.maxY - size.height - margin)
            case .center:
                origin = CGPoint(x: canvasRect.midX - size.width * 0.5, y: canvasRect.midY - size.height * 0.5)
            }
        }

        // Clamp strictly inside canvasRect
        let clampedX = max(canvasRect.minX, min(canvasRect.maxX - size.width, origin.x))
        let clampedY = max(canvasRect.minY, min(canvasRect.maxY - size.height, origin.y))
        return CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: size)
    }

    /// Corner handles (TL, TR, BR, BL) for interactive drag-resizing in the capture overlay.
    static func cornerHandles(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.minY)
        ]
    }

    static func hitTest(point: CGPoint, watermarkRect: CGRect, allowResize: Bool) -> WatermarkHitPart? {
        if allowResize {
            for (idx, corner) in cornerHandles(for: watermarkRect).enumerated() {
                if hypot(point.x - corner.x, point.y - corner.y) <= 9.0 {
                    return .cornerHandle(index: idx)
                }
            }
        }
        if watermarkRect.insetBy(dx: -6, dy: -6).contains(point) {
            return .body
        }
        return nil
    }

    /// Renders the watermark into a CGContext whose coordinate space matches logical view points (AppKit bottom-left origin).
    static func draw(
        config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        in ctx: CGContext,
        canvasRect: CGRect,
        allowPreviewPlaceholder: Bool = false
    ) {
        guard allowPreviewPlaceholder || hasRenderableContent(for: config) else { return }
        let rect = resolvedRect(for: config, override: override, in: canvasRect)
        let alpha = max(0.05, min(1.0, config.opacity))
        let baseScale = override?.scaleMultiplier ?? 1.0

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)

        switch config.kind {
        case .text:
            let content = config.text.isEmpty ? "WeSnap" : config.text
            let baseStroke = config.strokeEnabled ? config.clampedStrokeWidth * baseScale : 0.0
            let usesShadow = !config.strokeEnabled && rect.width >= 12 && rect.height >= 12
            // Fit the actual glyph metrics (not just the nominal font size) inside the
            // already canvas-clamped rect. Iterate twice for ceil/rounding stability.
            var effectiveScale = baseScale
            var font = config.resolvedFont(scaleMultiplier: effectiveScale)
            var effectiveStroke = baseStroke
            var textSize = (content as NSString).size(withAttributes: [.font: font])
            for _ in 0..<3 {
                // Shadow-blurred fill (stroke disabled) extends a few points beyond glyph
                // metrics; reserve that halo so the painted ROI stays inside the rect.
                let pad = effectiveStroke > 0 ? ceil(effectiveStroke) : (usesShadow ? 4.0 : 0.0)
                let blockW = ceil(textSize.width) + pad * 2
                let blockH = ceil(textSize.height) + pad * 2
                let fit = min(1.0, rect.width / max(1, blockW), rect.height / max(1, blockH))
                guard fit < 0.999 else { break }
                effectiveScale *= fit
                font = config.resolvedFont(scaleMultiplier: effectiveScale)
                effectiveStroke = config.strokeEnabled ? config.clampedStrokeWidth * effectiveScale : 0.0
                textSize = (content as NSString).size(withAttributes: [.font: font])
            }
            let drawPt = CGPoint(
                x: rect.midX - textSize.width * 0.5,
                y: rect.midY - textSize.height * 0.5
            )

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            if effectiveStroke > 0 {
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                let strokePct = (effectiveStroke * 2.0 / max(1.0, font.pointSize)) * 100.0
                let strokeAttrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .strokeColor: config.strokeColor,
                    .strokeWidth: NSNumber(value: Double(strokePct))
                ]
                (content as NSString).draw(at: drawPt, withAttributes: strokeAttrs)

                let fillAttrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: config.textColor
                ]
                (content as NSString).draw(at: drawPt, withAttributes: fillAttrs)
            } else {
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: config.textColor
                ]
                if usesShadow {
                    let shadow = NSShadow()
                    shadow.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.45)
                    shadow.shadowOffset = NSSize(width: 0, height: -1)
                    shadow.shadowBlurRadius = 3.0
                    attrs[.shadow] = shadow
                }
                (content as NSString).draw(at: drawPt, withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()

        case .emoji:
            let content = config.emoji.isEmpty ? "✨" : config.emoji
            var effectiveScale = baseScale
            var fontSize = max(0.1, min(260, config.emojiSize * effectiveScale))
            var sz = (content as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)])
            for _ in 0..<2 {
                let fit = min(1.0, rect.width / max(1, sz.width), rect.height / max(1, sz.height))
                guard fit < 0.999 else { break }
                effectiveScale *= fit
                fontSize = max(0.1, min(260, config.emojiSize * effectiveScale))
                sz = (content as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)])
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize)
            ]
            let drawPt = CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            (content as NSString).draw(at: drawPt, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .image:
            if let cg = loadWatermarkCGImage(path: config.imagePath) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: rect)
            } else if allowPreviewPlaceholder {
                // A placeholder is only appropriate in the settings preview, never a real capture.
                ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.35).cgColor)
                let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let label = "未选择图片" as NSString
                let sz = label.size(withAttributes: attrs)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                label.draw(at: CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    /// Draws the interactive WeChat-green edit frame & corner handles when watermark drag mode is active.
    static func drawInteractiveFrame(for rect: CGRect, allowResize: Bool, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let padded = rect.insetBy(dx: -3, dy: -3)
        ctx.setStrokeColor(WeSnapTheme.green.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(padded)
        ctx.setLineDash(phase: 0, lengths: [])

        if allowResize {
            for pt in cornerHandles(for: padded) {
                let r = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(WeSnapTheme.green.cgColor)
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: r)
            }
        }
    }

    /// Pure-CPU pre-rendered premultiplied BGRA watermark buffer storing ONLY the tight non-transparent ROI
    /// (~12 KB instead of 33 MB at 4K) for <0.05 ms in-place alpha blending without any GPU/CoreImage overhead.
    struct CachedBGRAOverlay: Sendable {
        /// Tightly packed BGRA pixels of dimensions `roiWidth × roiHeight` (row stride = `roiWidth * 4`).
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let roiX0: Int
        let roiY0: Int
        let roiX1: Int
        let roiY1: Int

        var roiWidth: Int { max(0, roiX1 - roiX0) }
        var roiHeight: Int { max(0, roiY1 - roiY0) }
    }

    static func makeOverlayBGRA(
        config: WatermarkConfig,
        override: WatermarkSessionOverride?,
        pixelSize: CGSize,
        scaleFactor: CGFloat
    ) -> CachedBGRAOverlay? {
        let w = max(1, Int(pixelSize.width.rounded()))
        let h = max(1, Int(pixelSize.height.rounded()))
        var fullBytes = [UInt8](repeating: 0, count: w * h * 4)
        let rendered: Bool = fullBytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: WeSnapTheme.sRGBColorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            let safeScale = max(1.0, scaleFactor)
            let logicalBounds = CGRect(x: 0, y: 0, width: CGFloat(w) / safeScale, height: CGFloat(h) / safeScale)
            ctx.scaleBy(x: safeScale, y: safeScale)
            draw(config: config, override: override, in: ctx, canvasRect: logicalBounds)
            return true
        }
        guard rendered else { return nil }

        // Compute tight non-transparent bounding box once and retain ONLY the tight ROI bytes
        var minX = w, minY = h, maxX = -1, maxY = -1
        fullBytes.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for y in 0..<h {
                let rowOff = y * w * 4
                for x in 0..<w {
                    if ptr[rowOff + x * 4 + 3] != 0 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        if maxX < minX || maxY < minY {
            return CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
        }
        let roiW = maxX - minX + 1
        let roiH = maxY - minY + 1
        let roiRowBytes = roiW * 4
        let fullRowBytes = w * 4
        var compact = [UInt8](repeating: 0, count: roiH * roiRowBytes)
        fullBytes.withUnsafeBytes { srcRaw in
            compact.withUnsafeMutableBytes { dstRaw in
                guard let sPtr = srcRaw.baseAddress, let dPtr = dstRaw.baseAddress else { return }
                for dy in 0..<roiH {
                    let srcOff = (minY + dy) * fullRowBytes + minX * 4
                    let dstOff = dy * roiRowBytes
                    memcpy(dPtr + dstOff, sPtr + srcOff, roiRowBytes)
                }
            }
        }
        return CachedBGRAOverlay(
            bytes: compact,
            width: w,
            height: h,
            roiX0: minX,
            roiY0: minY,
            roiX1: maxX + 1,
            roiY1: maxY + 1
        )
    }
}
