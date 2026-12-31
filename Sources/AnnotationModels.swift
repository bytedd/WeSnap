import Cocoa
import ImageIO
import UniformTypeIdentifiers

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
        NSColor(calibratedRed: 0.96, green: 0.26, blue: 0.21, alpha: 1.0), // Red (WeChat default)
        NSColor(calibratedRed: 0.99, green: 0.78, blue: 0.15, alpha: 1.0), // Yellow
        NSColor(calibratedRed: 0.13, green: 0.59, blue: 0.95, alpha: 1.0), // Blue
        WeSnapTheme.green,                                                  // WeChat Green
        NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.12, alpha: 1.0), // Charcoal Black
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
            return !symbol.isEmpty && rect.width >= 2 && rect.height >= 2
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
        case .text(let origin, let text, let color, let fontSize):
            return .text(
                origin: CGPoint(x: origin.x + dx, y: origin.y + dy),
                text: text,
                color: color,
                fontSize: fontSize
            )
        }
    }

    private struct TextMeasureKey: Hashable, Sendable {
        let text: String
        let fontSizeTenths: Int
    }

    private final class TextSizeCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [TextMeasureKey: CGSize] = [:]

        func get(_ key: TextMeasureKey) -> CGSize? {
            lock.withLock { cache[key] }
        }

        func set(_ value: CGSize, for key: TextMeasureKey) {
            lock.withLock {
                if cache.count >= 256 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[key] = value
            }
        }
    }

    /// Bounded thread-safe cache for CoreText string measurement so 120Hz hover hit-testing never re-layouts text.
    private static let textSizeCache = TextSizeCacheBox()

    private static func cachedTextSize(for text: String, fontSize: CGFloat) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let key = TextMeasureKey(text: text, fontSizeTenths: Int((fontSize * 10).rounded()))
        if let cached = textSizeCache.get(key) { return cached }
        let sz = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
        textSizeCache.set(sz, for: key)
        return sz
    }

    /// Bounding rectangle of the annotation in view points (used for text frames and fast hit-test rejection).
    func boundingRect() -> CGRect {
        switch self {
        case .rectangle(let rect, _, _), .ellipse(let rect, _, _), .emoji(let rect, _):
            return rect.standardized
        case .arrow(let start, let end, _, _), .line(let start, let end, _, _, _):
            return CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
        case .polyline(let points, _, _), .brush(let points, _, _), .mosaic(let points, _, _), .solidMask(let points, _, _):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points.dropFirst() {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .text(let origin, let text, _, let fontSize):
            guard !text.isEmpty else { return CGRect(origin: origin, size: .zero) }
            return CGRect(origin: origin, size: Self.cachedTextSize(for: text, fontSize: fontSize))
        }
    }

    /// Hit-tests `point` against this annotation (perimeter for hollow shapes, stroke for arrows/brushes, full box for text).
    func hitTest(point: CGPoint, tolerance: CGFloat = 8.0) -> Bool {
        switch self {
        case .rectangle(let rawRect, _, let lineWidth):
            let r = rawRect.standardized
            let tol = max(tolerance, lineWidth * 0.5 + 5.0)
            let outer = r.insetBy(dx: -tol, dy: -tol)
            guard outer.contains(point) else { return false }
            let inner = r.insetBy(dx: tol, dy: tol)
            if inner.width > 0 && inner.height > 0 && inner.contains(point) {
                return false
            }
            return true

        case .ellipse(let rawRect, _, let lineWidth):
            let r = rawRect.standardized
            let tol = max(tolerance, lineWidth * 0.5 + 5.0)
            guard r.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            let rx = max(1, r.width * 0.5)
            let ry = max(1, r.height * 0.5)
            let dx = point.x - r.midX
            let dy = point.y - r.midY
            let nx = dx / rx
            let ny = dy / ry
            // Gradient distance approximation: |f(x,y)| / |∇f(x,y)| stays accurate even on eccentric ellipses
            // (where min(rx, ry) would falsely inflate horizontal hit width).
            let f = nx * nx + ny * ny - 1.0
            let gx = 2.0 * dx / (rx * rx)
            let gy = 2.0 * dy / (ry * ry)
            let gradNorm = hypot(gx, gy)
            guard gradNorm > 1e-6 else { return false }
            let approxPxDist = abs(f) / gradNorm
            return approxPxDist <= tol

        case .arrow(let start, let end, _, let lineWidth), .line(let start, let end, _, _, let lineWidth):
            let tol = max(tolerance, lineWidth * 0.5 + 6.0)
            let minX = min(start.x, end.x) - tol, maxX = max(start.x, end.x) + tol
            let minY = min(start.y, end.y) - tol, maxY = max(start.y, end.y) + tol
            guard point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY else { return false }
            return Self.distanceSquaredToSegment(point: point, a: start, b: end) <= tol * tol

        case .polyline(let points, _, let lineWidth):
            guard points.count >= 2 else { return false }
            let tol = max(tolerance, lineWidth * 0.5 + 6.0)
            guard boundingRect().insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            let tolSq = tol * tol
            for i in 1..<points.count {
                if Self.distanceSquaredToSegment(point: point, a: points[i - 1], b: points[i]) <= tolSq {
                    return true
                }
            }
            return false

        case .brush(let points, _, let lineWidth):
            guard !points.isEmpty else { return false }
            let tol = max(tolerance, lineWidth * 0.5 + 5.0)
            guard boundingRect().insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            let tolSq = tol * tol
            if points.count == 1 {
                let dx = point.x - points[0].x, dy = point.y - points[0].y
                return dx * dx + dy * dy <= tolSq
            }
            for i in 1..<points.count {
                if Self.distanceSquaredToSegment(point: point, a: points[i - 1], b: points[i]) <= tolSq {
                    return true
                }
            }
            return false

        case .mosaic(let points, let brushWidth, _), .solidMask(let points, let brushWidth, _):
            guard !points.isEmpty else { return false }
            let tol = max(tolerance, brushWidth * 0.5 + 2.0)
            guard boundingRect().insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            let tolSq = tol * tol
            if points.count == 1 {
                let dx = point.x - points[0].x, dy = point.y - points[0].y
                return dx * dx + dy * dy <= tolSq
            }
            for i in 1..<points.count {
                if Self.distanceSquaredToSegment(point: point, a: points[i - 1], b: points[i]) <= tolSq {
                    return true
                }
            }
            return false

        case .emoji(let rect, let symbol):
            return !symbol.isEmpty && rect.insetBy(dx: -4, dy: -4).contains(point)
        case .text(_, let text, _, _):
            guard !text.isEmpty else { return false }
            return boundingRect().insetBy(dx: -6, dy: -4).contains(point)
        }
    }

    /// Anchor dots drawn on screen when the user hovers over an annotation to indicate it can be dragged.
    func hoverHandles() -> [CGPoint] {
        let editable = editableHandles()
        if !editable.isEmpty {
            return editable.map(\.point)
        }
        switch self {
        case .brush(let points, _, _), .mosaic(let points, _, _), .solidMask(let points, _, _):
            guard let first = points.first else { return [] }
            if points.count == 1 { return [first] }
            if points.count == 2 { return [first, points[1]] }
            return [first, points[points.count / 2], points[points.count - 1]]
        default:
            return []
        }
    }

    /// Interactive handles that support direct-manipulation dragging (rectangle corners, ellipse cardinals, arrow endpoints, text corners).
    func editableHandles() -> [(handle: AnnotationHandle, point: CGPoint)] {
        switch self {
        case .rectangle(let rawRect, _, _), .emoji(let rawRect, _):
            let r = rawRect.standardized
            return [
                (.rectTopLeft, CGPoint(x: r.minX, y: r.maxY)),
                (.rectTopRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.rectBottomRight, CGPoint(x: r.maxX, y: r.minY)),
                (.rectBottomLeft, CGPoint(x: r.minX, y: r.minY))
            ]
        case .ellipse(let rawRect, _, _):
            let r = rawRect.standardized
            return [
                (.ellipseTop, CGPoint(x: r.midX, y: r.maxY)),
                (.ellipseRight, CGPoint(x: r.maxX, y: r.midY)),
                (.ellipseBottom, CGPoint(x: r.midX, y: r.minY)),
                (.ellipseLeft, CGPoint(x: r.minX, y: r.midY))
            ]
        case .arrow(let start, let end, _, _):
            return [(.arrowStart, start), (.arrowEnd, end)]
        case .line(let start, let end, _, _, _):
            return [(.lineStart, start), (.lineEnd, end)]
        case .polyline(let points, _, _):
            return points.enumerated().map { (.polylineVertex($0.offset), $0.element) }
        case .text:
            let r = boundingRect().insetBy(dx: -4, dy: -2)
            return [
                (.textTopLeft, CGPoint(x: r.minX, y: r.maxY)),
                (.textTopRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.textBottomRight, CGPoint(x: r.maxX, y: r.minY)),
                (.textBottomLeft, CGPoint(x: r.minX, y: r.minY))
            ]
        default:
            return []
        }
    }

    /// Returns the closest editable handle within `radius` view points of `point`, if any.
    func hitTestHandle(point: CGPoint, radius: CGFloat = 9.0) -> AnnotationHandle? {
        let handles = editableHandles()
        guard !handles.isEmpty else { return nil }
        let maxDistSq = radius * radius
        var best: (handle: AnnotationHandle, distSq: CGFloat)?
        for entry in handles {
            let dx = point.x - entry.point.x
            let dy = point.y - entry.point.y
            let dSq = dx * dx + dy * dy
            if dSq <= maxDistSq && (best == nil || dSq < best!.distSq) {
                best = (entry.handle, dSq)
            }
        }
        return best?.handle
    }

    /// Returns an updated annotation after dragging one of its editable handles to `dragPoint`.
    func adjustingHandle(_ handle: AnnotationHandle, to dragPoint: CGPoint) -> AnnotationItem {
        switch self {
        case .rectangle(let rawRect, let color, let lineWidth):
            let r = rawRect.standardized
            let anchor: CGPoint
            switch handle {
            case .rectTopLeft: anchor = CGPoint(x: r.maxX, y: r.minY)
            case .rectTopRight: anchor = CGPoint(x: r.minX, y: r.minY)
            case .rectBottomRight: anchor = CGPoint(x: r.minX, y: r.maxY)
            case .rectBottomLeft: anchor = CGPoint(x: r.maxX, y: r.maxY)
            default: return self
            }
            let updated = CGRect(
                x: min(anchor.x, dragPoint.x),
                y: min(anchor.y, dragPoint.y),
                width: abs(dragPoint.x - anchor.x),
                height: abs(dragPoint.y - anchor.y)
            )
            return .rectangle(rect: updated, color: color, lineWidth: lineWidth)

        case .emoji(let rect, let symbol):
            let anchor: CGPoint
            let direction: CGPoint
            switch handle {
            case .rectTopLeft:
                anchor = CGPoint(x: rect.maxX, y: rect.minY)
                direction = CGPoint(x: -1, y: 1)
            case .rectTopRight:
                anchor = CGPoint(x: rect.minX, y: rect.minY)
                direction = CGPoint(x: 1, y: 1)
            case .rectBottomRight:
                anchor = CGPoint(x: rect.minX, y: rect.maxY)
                direction = CGPoint(x: 1, y: -1)
            case .rectBottomLeft:
                anchor = CGPoint(x: rect.maxX, y: rect.maxY)
                direction = CGPoint(x: -1, y: -1)
            default: return self
            }
            let projected = ((dragPoint.x - anchor.x) * direction.x + (dragPoint.y - anchor.y) * direction.y) / 2
            let size = max(min(16, rect.width), projected)
            let origin = CGPoint(x: direction.x < 0 ? anchor.x - size : anchor.x,
                                 y: direction.y < 0 ? anchor.y - size : anchor.y)
            return .emoji(rect: CGRect(origin: origin, size: CGSize(width: size, height: size)), symbol: symbol)

        case .ellipse(let rawRect, let color, let lineWidth):
            let r = rawRect.standardized
            let updated: CGRect
            switch handle {
            case .ellipseTop:
                updated = CGRect(x: r.minX, y: min(r.minY, dragPoint.y), width: r.width, height: abs(dragPoint.y - r.minY))
            case .ellipseBottom:
                updated = CGRect(x: r.minX, y: min(r.maxY, dragPoint.y), width: r.width, height: abs(dragPoint.y - r.maxY))
            case .ellipseRight:
                updated = CGRect(x: min(r.minX, dragPoint.x), y: r.minY, width: abs(dragPoint.x - r.minX), height: r.height)
            case .ellipseLeft:
                updated = CGRect(x: min(r.maxX, dragPoint.x), y: r.minY, width: abs(dragPoint.x - r.maxX), height: r.height)
            default:
                return self
            }
            return .ellipse(rect: updated, color: color, lineWidth: lineWidth)

        case .arrow(let start, let end, let color, let lineWidth):
            switch handle {
            case .arrowStart:
                return .arrow(start: dragPoint, end: end, color: color, lineWidth: lineWidth)
            case .arrowEnd:
                return .arrow(start: start, end: dragPoint, color: color, lineWidth: lineWidth)
            default:
                return self
            }
        case .line(let start, let end, let orientation, let color, let lineWidth):
            switch handle {
            case .lineStart:
                let constrained = Self.constrainedLinePoint(from: end, to: dragPoint, orientation: orientation)
                return .line(start: constrained, end: end, orientation: orientation, color: color, lineWidth: lineWidth)
            case .lineEnd:
                let constrained = Self.constrainedLinePoint(from: start, to: dragPoint, orientation: orientation)
                return .line(start: start, end: constrained, orientation: orientation, color: color, lineWidth: lineWidth)
            default:
                return self
            }
        case .polyline(let points, let color, let lineWidth):
            if case .polylineVertex(let idx) = handle, points.indices.contains(idx) {
                var updated = points
                updated[idx] = dragPoint
                return .polyline(points: updated, color: color, lineWidth: lineWidth)
            }
            return self
        case .text(let origin, let text, let color, let fontSize):
            guard !text.isEmpty else { return self }
            let origBox = CGRect(origin: origin, size: Self.cachedTextSize(for: text, fontSize: fontSize))
            let handleBox = origBox.insetBy(dx: -4, dy: -2)
            let anchor: CGPoint
            let origHandle: CGPoint
            switch handle {
            case .textTopLeft:
                anchor = CGPoint(x: origBox.maxX, y: origBox.minY)
                origHandle = CGPoint(x: handleBox.minX, y: handleBox.maxY)
            case .textTopRight:
                anchor = CGPoint(x: origBox.minX, y: origBox.minY)
                origHandle = CGPoint(x: handleBox.maxX, y: handleBox.maxY)
            case .textBottomRight:
                anchor = CGPoint(x: origBox.minX, y: origBox.maxY)
                origHandle = CGPoint(x: handleBox.maxX, y: handleBox.minY)
            case .textBottomLeft:
                anchor = CGPoint(x: origBox.maxX, y: origBox.maxY)
                origHandle = CGPoint(x: handleBox.minX, y: handleBox.minY)
            default:
                return self
            }
            let origDx = origHandle.x - anchor.x
            let origDy = origHandle.y - anchor.y
            let origDiag = max(1, hypot(origDx, origDy))
            let ux = origDx / origDiag
            let uy = origDy / origDiag
            // Project drag vector onto the corner diagonal so dragging inward past the anchor
            // smoothly clamps to minTextFontSize instead of inverting and growing again.
            let projected = (dragPoint.x - anchor.x) * ux + (dragPoint.y - anchor.y) * uy
            let rawScale = projected / origDiag
            let rawFontSize = fontSize * rawScale
            let clamped = max(Self.minTextFontSize, min(Self.maxTextFontSize, rawFontSize))
            let snappedFontSize = (clamped * 2).rounded() / 2
            let newSize = Self.cachedTextSize(for: text, fontSize: snappedFontSize)
            let newOrigin: CGPoint
            switch handle {
            case .textTopLeft:
                newOrigin = CGPoint(x: anchor.x - newSize.width, y: anchor.y)
            case .textTopRight:
                newOrigin = CGPoint(x: anchor.x, y: anchor.y)
            case .textBottomRight:
                newOrigin = CGPoint(x: anchor.x, y: anchor.y - newSize.height)
            case .textBottomLeft:
                newOrigin = CGPoint(x: anchor.x - newSize.width, y: anchor.y - newSize.height)
            default:
                newOrigin = origin
            }
            return .text(origin: newOrigin, text: text, color: color, fontSize: snappedFontSize)
        default:
            return self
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

    private static func distanceSquaredToSegment(point p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        if lenSq < 0.0001 {
            let dx = p.x - a.x, dy = p.y - a.y
            return dx * dx + dy * dy
        }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let dx = p.x - (a.x + t * vx)
        let dy = p.y - (a.y + t * vy)
        return dx * dx + dy * dy
    }
}

final class AnnotationRenderer {
    private static let bitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Generates a compact downscaled anti-Depix mosaic source image (`~30-80 KB` instead of a full-screen 35 MB buffer).
    /// Applies per-block cryptographic random color jitter (destroying deterministic RGB averages targeted by Depix attacks)
    /// or 100% opaque solid redaction (zero entropy, mathematically irreversible) when `solidRedaction` is enabled.
    static func makePixelatedImage(
        from baseImage: CGImage,
        blockSize: CGFloat,
        scaleFactor: CGFloat,
        solidRedaction: Bool = false
    ) -> CGImage? {
        let w = baseImage.width
        let h = baseImage.height
        guard w > 0, h > 0 else { return nil }
        let effectiveBlock = max(12.0, blockSize)
        let step = max(6, Int((effectiveBlock * scaleFactor).rounded()))
        let smallW = max(1, (w + step - 1) / step)
        let smallH = max(1, (h + step - 1) / step)

        guard let smallCtx = CGContext(
            data: nil,
            width: smallW,
            height: smallH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        if solidRedaction {
            smallCtx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0).cgColor)
            smallCtx.fill(CGRect(x: 0, y: 0, width: smallW, height: smallH))
            return smallCtx.makeImage()
        }

        smallCtx.interpolationQuality = .medium
        smallCtx.draw(baseImage, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))

        // Anti-Depix hardening: perturb each mosaic block's RGB channels independently with cryptographic random jitter (±22)
        // so deterministic pixel-average dictionary attacks cannot invert obscured text and tiles stay visibly distinct.
        var rng = SystemRandomNumberGenerator()
        guard let data = smallCtx.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<smallH {
            for x in 0..<smallW {
                let offset = y * smallCtx.bytesPerRow + x * 4
                for channel in 0..<3 {
                    let jitter = Int.random(in: -22...22, using: &rng)
                    pixels[offset + channel] = UInt8(clamping: Int(pixels[offset + channel]) + jitter)
                }
                pixels[offset + 3] = 255
            }
        }
        return smallCtx.makeImage()
    }

    /// Returns a full-size source with solid privacy masks already painted.
    /// Mosaic blocks that cross a solid-mask boundary must never average pixels
    /// hidden beneath that mask; sampling this sanitized source only sees the
    /// known cover colour, while the caller still paints the exact solid layer last.
    static func makeSanitizedMosaicSource(
        from baseImage: CGImage,
        viewSize: CGSize,
        solidMasks: [AnnotationItem]
    ) -> CGImage? {
        guard !solidMasks.isEmpty, baseImage.width > 0, baseImage.height > 0,
              viewSize.width > 0, viewSize.height > 0 else { return baseImage }
        guard let ctx = CGContext(
            data: nil,
            width: baseImage.width,
            height: baseImage.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        let viewBounds = CGRect(origin: .zero, size: viewSize)
        ctx.scaleBy(x: CGFloat(baseImage.width) / viewSize.width,
                    y: CGFloat(baseImage.height) / viewSize.height)
        ctx.draw(baseImage, in: viewBounds)
        for mask in solidMasks {
            draw(item: mask, in: ctx, viewBounds: viewBounds, pixelatedCache: [:])
        }
        return ctx.makeImage()
    }

    static func drawAnnotations(
        _ items: [AnnotationItem], in ctx: CGContext,
        viewBounds: CGRect, pixelatedCache: [Int: CGImage]
    ) {
        // Privacy masks must not be weakened by later mosaic strokes.
        // Keep the relative order of each class; ordinary annotation may safely cover masks.
        for item in items {
            if case .mosaic = item {
                draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
        for item in items {
            if case .solidMask = item {
                draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
        for item in items {
            switch item {
            case .mosaic, .solidMask: continue
            default: draw(item: item, in: ctx, viewBounds: viewBounds, pixelatedCache: pixelatedCache)
            }
        }
    }

    /// Draws an annotation item inside a CGContext whose coordinate space matches view points (origin bottom-left).
    static func draw(
        item: AnnotationItem,
        in ctx: CGContext,
        viewBounds: CGRect,
        pixelatedCache: [Int: CGImage]
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item {
        case .rectangle(let rect, let color, let lineWidth):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(rect.standardized)

        case .ellipse(let rect, let color, let lineWidth):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect.standardized)

        case .arrow(let start, let end, let color, let lineWidth):
            drawWeChatArrow(in: ctx, start: start, end: end, color: color, lineWidth: lineWidth)

        case .line(let start, let end, _, let color, let lineWidth):
            guard hypot(end.x - start.x, end.y - start.y) >= 2 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()

        case .polyline(let points, let color, let lineWidth):
            guard points.count >= 2 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: points[0])
            for pt in points.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.strokePath()

        case .brush(let points, let color, let lineWidth):
            guard points.count >= 2 else {
                if let p = points.first {
                    ctx.setFillColor(color.cgColor)
                    ctx.fillEllipse(in: CGRect(x: p.x - lineWidth / 2, y: p.y - lineWidth / 2, width: lineWidth, height: lineWidth))
                }
                return
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: points[0])
            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                ctx.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                ctx.addLine(to: last)
            }
            ctx.strokePath()

        case .mosaic(let points, let brushWidth, let blockSize):
            guard !points.isEmpty else { return }
            let key = Int(blockSize.rounded())

            let path = CGMutablePath()
            if points.count == 1 {
                let p = points[0]
                path.addEllipse(in: CGRect(x: p.x - brushWidth / 2, y: p.y - brushWidth / 2, width: brushWidth, height: brushWidth))
            } else {
                path.move(to: points[0])
                for p in points.dropFirst() {
                    path.addLine(to: p)
                }
            }
            let stroked = points.count == 1
                ? path
                : path.copy(strokingWithWidth: brushWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.addPath(stroked)
            ctx.clip()
            if let pixImage = pixelatedCache[key] {
                ctx.interpolationQuality = .none
                ctx.draw(pixImage, in: viewBounds)
            } else {
                // Fail-closed privacy fallback: never leak unredacted pixels if mosaic cache is missing.
                ctx.setFillColor(CGColor(colorSpace: WeSnapTheme.sRGBColorSpace, components: [30.0 / 255.0, 28.0 / 255.0, 28.0 / 255.0, 1.0])!)
                ctx.fill(viewBounds)
            }

        case .solidMask(let points, let brushWidth, let color):
            guard !points.isEmpty else { return }
            if points.count == 1 {
                let p = points[0]
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - brushWidth / 2, y: p.y - brushWidth / 2, width: brushWidth, height: brushWidth))
            } else {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(brushWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: points[0])
                for p in points.dropFirst() {
                    ctx.addLine(to: p)
                }
                ctx.strokePath()
            }

        case .emoji(let rect, let symbol):
            guard !symbol.isEmpty, rect.width > 0, rect.height > 0 else { return }
            let font = NSFont(name: "AppleColorEmoji", size: rect.height) ?? NSFont.systemFont(ofSize: rect.height)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let glyph = symbol as NSString
            let measured = glyph.size(withAttributes: attrs)
            guard measured.width > 0, measured.height > 0 else { return }
            let scale = min(rect.width / measured.width, rect.height / measured.height)
            ctx.translateBy(x: rect.midX - measured.width * scale / 2,
                            y: rect.midY - measured.height * scale / 2)
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            glyph.draw(at: .zero, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .text(let origin, let text, let color, let fontSize):
            guard !text.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: color
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            (text as NSString).draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawWeChatArrow(in ctx: CGContext, start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.45, max(14, lineWidth * 4.4))
        let headWidth = headLength * 0.72
        let tailWidth = max(1.6, lineWidth * 0.55)
        let neckWidth = max(3.0, lineWidth * 1.15)
        let shaftLength = max(0, length - headLength * 0.78)

        ctx.translateBy(x: start.x, y: start.y)
        ctx.rotate(by: angle)

        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: -tailWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength, y: -neckWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength - headLength * 0.14, y: -headWidth / 2))
        ctx.addLine(to: CGPoint(x: length, y: 0))
        ctx.addLine(to: CGPoint(x: shaftLength - headLength * 0.14, y: headWidth / 2))
        ctx.addLine(to: CGPoint(x: shaftLength, y: neckWidth / 2))
        ctx.addLine(to: CGPoint(x: 0, y: tailWidth / 2))
        ctx.closePath()

        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }

    /// Renders the final cropped Retina CGImage, optionally with annotations and watermark composited.
    /// Uses an O(1) zero-copy `CGImage.cropping(to:)` fast path whenever no annotations or watermark need compositing.
    static func renderCroppedImage(
        baseImage: CGImage,
        viewSize: CGSize,
        scaleFactor: CGFloat,
        selectionRect: CGRect,
        annotations: [AnnotationItem],
        pixelatedCache: [Int: CGImage],
        includeAnnotations: Bool = true,
        watermarkConfig: WatermarkConfig? = nil,
        watermarkOverride: WatermarkSessionOverride? = nil
    ) -> CGImage? {
        let rect = selectionRect.standardized.intersection(CGRect(origin: .zero, size: viewSize))
        guard rect.width >= 1, rect.height >= 1 else { return nil }

        // When both mask kinds coexist, rebuild mosaic caches from a source that already
        // contains the solid cover. This prevents a block straddling a solid boundary from
        // carrying an average derived from the original protected pixels into visible output.
        var effectivePixelatedCache = pixelatedCache
        if includeAnnotations {
            let solidMasks = annotations.filter {
                if case .solidMask = $0 { return true }
                return false
            }
            let mosaicBlockSizes = Set(annotations.compactMap { item -> Int? in
                if case .mosaic(_, _, let blockSize) = item { return Int(blockSize.rounded()) }
                return nil
            }).intersection(pixelatedCache.keys)
            if !solidMasks.isEmpty, !mosaicBlockSizes.isEmpty {
                let sanitized = makeSanitizedMosaicSource(
                    from: baseImage, viewSize: viewSize, solidMasks: solidMasks
                )
                for size in mosaicBlockSizes {
                    effectivePixelatedCache[size] = sanitized.flatMap {
                        makePixelatedImage(from: $0, blockSize: CGFloat(size),
                                           scaleFactor: CGFloat(baseImage.width) / viewSize.width)
                    }
                }
            }
        }

        let pixelW = max(1, Int((rect.width * scaleFactor).rounded()))
        let pixelH = max(1, Int((rect.height * scaleFactor).rounded()))
        let shouldDrawWatermark = (watermarkConfig != nil)

        // Zero-copy fast path: when no annotations and no watermark are drawn and baseImage matches viewSize * scaleFactor,
        // crop directly from the immutable CGImage backing store (0 extra bitmap allocation, ~100x faster).
        if (!includeAnnotations || annotations.isEmpty) && !shouldDrawWatermark,
           viewSize.width > 0, viewSize.height > 0 {
            let scaleX = CGFloat(baseImage.width) / viewSize.width
            let scaleY = CGFloat(baseImage.height) / viewSize.height
            if abs(scaleX - scaleFactor) < 0.05 && abs(scaleY - scaleFactor) < 0.05 {
                let cropX = max(0, min(baseImage.width - 1, Int((rect.minX * scaleX).rounded())))
                let cropYTop = max(0, min(baseImage.height - 1, Int(((viewSize.height - rect.maxY) * scaleY).rounded())))
                let clampedW = max(1, min(baseImage.width - cropX, pixelW))
                let clampedH = max(1, min(baseImage.height - cropYTop, pixelH))
                if let cropped = baseImage.cropping(to: CGRect(x: cropX, y: cropYTop, width: clampedW, height: clampedH)) {
                    return cropped
                }
            }
        }

        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: WeSnapTheme.sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scaleFactor, y: scaleFactor)
        ctx.translateBy(x: -rect.origin.x, y: -rect.origin.y)

        let fullBounds = CGRect(origin: .zero, size: viewSize)
        ctx.draw(baseImage, in: fullBounds)

        ctx.clip(to: rect)
        if includeAnnotations {
            drawAnnotations(annotations, in: ctx, viewBounds: fullBounds, pixelatedCache: effectivePixelatedCache)
        }
        if let wmConfig = watermarkConfig {
            WatermarkRenderer.draw(config: wmConfig, override: watermarkOverride, in: ctx, canvasRect: rect)
        }

        return ctx.makeImage()
    }

    /// Pre-renders selection-local non-mask annotations (rectangle, ellipse, arrow, brush, text)
    /// into a tight premultiplied BGRA ROI overlay for zero-overhead per-frame compositing during GIF/MP4 recording.
    static func makeOverlayBGRA(
        items: [AnnotationItem],
        selectionSize: CGSize,
        pixelSize: CGSize
    ) -> WatermarkRenderer.CachedBGRAOverlay? {
        guard !items.isEmpty,
              selectionSize.width >= 1, selectionSize.height >= 1,
              pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }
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
            ctx.interpolationQuality = .high
            let scaleX = CGFloat(w) / selectionSize.width
            let scaleY = CGFloat(h) / selectionSize.height
            ctx.scaleBy(x: scaleX, y: scaleY)
            let localBounds = CGRect(origin: .zero, size: selectionSize)
            ctx.clip(to: localBounds)
            drawAnnotations(items, in: ctx, viewBounds: localBounds, pixelatedCache: [:])
            return true
        }
        guard rendered else { return nil }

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
            return WatermarkRenderer.CachedBGRAOverlay(bytes: [], width: w, height: h, roiX0: 0, roiY0: 0, roiX1: 0, roiY1: 0)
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
        return WatermarkRenderer.CachedBGRAOverlay(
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
