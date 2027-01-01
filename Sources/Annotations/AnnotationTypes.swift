import Cocoa

enum AnnotationTool: Equatable {
    case none
    case rectangle
    case ellipse
    case arrow
    case line
    case brush
    case mosaic
    case solidMask
    case text
    case emoji
}

enum LineOrientation: Equatable, Sendable {
    case horizontal
    case vertical
    case free
    case polyline
}

struct AnnotationStyle {
    var color: NSColor
    var lineWidth: CGFloat
    var fontSize: CGFloat
    var mosaicBlockSize: CGFloat
    var lineOrientation: LineOrientation = .horizontal

    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.96, green: 0.26, blue: 0.21, alpha: 1.0), // Red (WeChat default)
        NSColor(srgbRed: 0.99, green: 0.78, blue: 0.15, alpha: 1.0), // Yellow
        NSColor(srgbRed: 0.13, green: 0.59, blue: 0.95, alpha: 1.0), // Blue
        WeSnapTheme.green,                                           // WeChat Green
        NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1.0), // Charcoal Black
        NSColor.white
    ]

    static let lineWidths: [CGFloat] = [2.5, 4.5, 7.5]
    static let fontSizes: [CGFloat] = [15, 22, 32]
    static let mosaicSizes: [CGFloat] = [10, 16, 24]

    static let `default` = AnnotationStyle(
        color: palette[0],
        lineWidth: lineWidths[0],
        fontSize: fontSizes[1],
        mosaicBlockSize: mosaicSizes[1]
    )
}

enum AnnotationHandle: Equatable, Sendable {
    case arrowStart
    case arrowEnd
    case lineStart
    case lineEnd
    case polylineVertex(Int)
    case textTopLeft
    case textTopRight
    case textBottomRight
    case textBottomLeft
    case rectTopLeft
    case rectTopRight
    case rectBottomRight
    case rectBottomLeft
    case ellipseTop
    case ellipseRight
    case ellipseBottom
    case ellipseLeft
}

enum AnnotationItem: Equatable {
    static let minTextFontSize: CGFloat = 10
    static let maxTextFontSize: CGFloat = 144

    case rectangle(rect: CGRect, color: NSColor, lineWidth: CGFloat)
    case ellipse(rect: CGRect, color: NSColor, lineWidth: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat)
    case line(start: CGPoint, end: CGPoint, orientation: LineOrientation, color: NSColor, lineWidth: CGFloat)
    case polyline(points: [CGPoint], color: NSColor, lineWidth: CGFloat)
    case brush(points: [CGPoint], color: NSColor, lineWidth: CGFloat)
    case mosaic(points: [CGPoint], brushWidth: CGFloat, blockSize: CGFloat)
    case solidMask(points: [CGPoint], brushWidth: CGFloat, color: NSColor)
    case text(origin: CGPoint, text: String, color: NSColor, fontSize: CGFloat)
    case emoji(rect: CGRect, symbol: String)
    case image(rect: CGRect, asset: ImageAnnotationAsset)

    var isPrivacyMask: Bool {
        switch self {
        case .mosaic, .solidMask: return true
        default: return false
        }
    }

    /// Whether the gesture produced a visible, editable annotation.
    /// Clicking without dragging must not leave invisible items in undo history or hit-testing.
    var isMeaningful: Bool {
        switch self {
        case .rectangle(let rect, _, _), .ellipse(let rect, _, _):
            let r = rect.standardized
            return r.width >= 2 && r.height >= 2
        case .arrow(let start, let end, _, _), .line(let start, let end, _, _, _):
            return hypot(end.x - start.x, end.y - start.y) >= 2
        case .polyline(let points, _, _):
            guard points.count >= 2 else { return false }
            for i in 1..<points.count {
                if hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) >= 2 {
                    return true
                }
            }
            return false
        case .brush(let points, _, _), .mosaic(let points, _, _), .solidMask(let points, _, _):
            return !points.isEmpty
        case .text(_, let text, _, _):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .emoji(let rect, let symbol):
            let r = rect.standardized
            return !symbol.isEmpty && r.width >= 2 && r.height >= 2
        case .image(let rect, let asset):
            let r = rect.standardized
            return r.width > 0 && r.height > 0 && asset.cgImage.width > 0 && asset.cgImage.height > 0
        }
    }

    /// Returns a copy of this annotation shifted by `(dx, dy)` in view points.
    func translated(by dx: CGFloat, dy: CGFloat) -> AnnotationItem {
        switch self {
        case .rectangle(let rect, let color, let lineWidth):
            return .rectangle(rect: rect.offsetBy(dx: dx, dy: dy), color: color, lineWidth: lineWidth)
        case .ellipse(let rect, let color, let lineWidth):
            return .ellipse(rect: rect.offsetBy(dx: dx, dy: dy), color: color, lineWidth: lineWidth)
        case .arrow(let start, let end, let color, let lineWidth):
            return .arrow(
                start: CGPoint(x: start.x + dx, y: start.y + dy),
                end: CGPoint(x: end.x + dx, y: end.y + dy),
                color: color,
                lineWidth: lineWidth
            )
        case .line(let start, let end, let orientation, let color, let lineWidth):
            return .line(
                start: CGPoint(x: start.x + dx, y: start.y + dy),
                end: CGPoint(x: end.x + dx, y: end.y + dy),
                orientation: orientation,
                color: color,
                lineWidth: lineWidth
            )
        case .polyline(let points, let color, let lineWidth):
            return .polyline(
                points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) },
                color: color,
                lineWidth: lineWidth
            )
        case .brush(let points, let color, let lineWidth):
            return .brush(
                points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) },
                color: color,
                lineWidth: lineWidth
            )
        case .mosaic(let points, let brushWidth, let blockSize):
            return .mosaic(
                points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) },
                brushWidth: brushWidth,
                blockSize: blockSize
            )
        case .solidMask(let points, let brushWidth, let color):
            return .solidMask(
                points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) },
                brushWidth: brushWidth,
                color: color
            )
        case .emoji(let rect, let symbol):
            return .emoji(rect: rect.offsetBy(dx: dx, dy: dy), symbol: symbol)
        case .image(let rect, let asset):
            return .image(rect: rect.offsetBy(dx: dx, dy: dy), asset: asset)
        case .text(let origin, let text, let color, let fontSize):
            return .text(
                origin: CGPoint(x: origin.x + dx, y: origin.y + dy),
                text: text,
                color: color,
                fontSize: fontSize
            )
        }
    }

    /// Returns a duplicated copy offset slightly from the original while staying visible inside `selectionRect`.
    func duplicated(within selectionRect: CGRect?, offset: CGPoint = CGPoint(x: 16, y: -16)) -> AnnotationItem {
        var dx = offset.x
        var dy = offset.y
        if let rect = selectionRect?.standardized, rect.width > 0, rect.height > 0 {
            let b = boundingRect()
            if b.maxX + dx > rect.maxX && b.minX - abs(dx) >= rect.minX {
                dx = -abs(dx)
            } else if b.maxX + dx > rect.maxX {
                dx = max(rect.minX - b.minX, rect.maxX - b.maxX)
            }
            if b.minY + dy < rect.minY && b.maxY + abs(dy) <= rect.maxY {
                dy = abs(dy)
            } else if b.minY + dy < rect.minY {
                dy = min(rect.maxY - b.maxY, rect.minY - b.minY)
            }
        }
        return moved(by: dx, dy: dy, within: selectionRect)
    }

    /// Keep imported images entirely inside the selection during direct manipulation.
    /// Other annotation tools retain their existing movement semantics.
    func moved(by dx: CGFloat, dy: CGFloat, within selectionRect: CGRect?) -> AnnotationItem {
        if case .image(let rect, let asset) = self {
            return .image(rect: ImageAnnotationGeometry.clampedRect(rect.offsetBy(dx: dx, dy: dy),
                                                                   within: selectionRect), asset: asset)
        }
        return translated(by: dx, dy: dy)
    }

    /// Constrains a dragged line endpoint relative to `anchor` according to `orientation`.
    /// When `orientation == .free` and `snapAxis == true` (e.g., Shift held), snaps to the nearest 45-degree angle.
    static func constrainedLinePoint(
        from anchor: CGPoint,
        to target: CGPoint,
        orientation: LineOrientation,
        snapAxis: Bool = false
    ) -> CGPoint {
        switch orientation {
        case .horizontal:
            return CGPoint(x: target.x, y: anchor.y)
        case .vertical:
            return CGPoint(x: anchor.x, y: target.y)
        case .free, .polyline:
            guard snapAxis else { return target }
            let dx = target.x - anchor.x
            let dy = target.y - anchor.y
            let len = hypot(dx, dy)
            guard len >= 1 else { return target }
            let sector = (atan2(dy, dx) / (.pi / 4)).rounded()
            let sectorInt = Int(sector)
            if sectorInt % 4 == 0 {
                return CGPoint(x: target.x, y: anchor.y)
            } else if abs(sectorInt) % 4 == 2 {
                return CGPoint(x: anchor.x, y: target.y)
            } else {
                let angle = sector * (.pi / 4)
                return CGPoint(x: anchor.x + cos(angle) * len, y: anchor.y + sin(angle) * len)
            }
        }
    }
}
