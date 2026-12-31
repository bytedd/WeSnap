import Cocoa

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
        normalizeValues()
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

    mutating func normalizeValues() {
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

    func normalized() -> WatermarkConfig {
        var copy = self
        copy.normalizeValues()
        return copy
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
        guard strokeWidth.isFinite else { return 2.0 }
        return max(0.5, min(8.0, strokeWidth))
    }

    func resolvedFont(scaleMultiplier: CGFloat = 1.0) -> NSFont {
        // No hard readability floor here: a large intrinsic watermark may legitimately be
        // shrunk to fit a tiny canvas, and a floor would make the final glyphs overflow.
        let safeScale = scaleMultiplier.isFinite ? scaleMultiplier : 1.0
        let size = max(0.1, min(180, fontSize * safeScale))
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
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard clean.count == 6,
              clean.allSatisfy({ $0.isHexDigit }),
              let val = UInt32(clean, radix: 16) else { return nil }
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
        guard scaleMultiplier.isFinite else {
            scaleMultiplier = 1.0
            return
        }
        scaleMultiplier = max(0.35, min(4.0, scaleMultiplier))
    }
}

enum WatermarkHitPart: Equatable {
    case body
    case cornerHandle(index: Int) // 0: TL, 1: TR, 2: BR, 3: BL
}
