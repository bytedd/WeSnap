import Cocoa

extension AnnotationItem {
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

    /// Bounded thread-safe cache for string measurement so 120Hz hover hit-testing never re-layouts text.
    private static let textSizeCache = TextSizeCacheBox()

    static func cachedTextSize(for text: String, fontSize: CGFloat) -> CGSize {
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
        case .rectangle(let rect, _, _), .ellipse(let rect, _, _), .emoji(let rect, _), .image(let rect, _):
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

    /// Generous padding in view points around `boundingRect()` required to contain stroke widths, arrowheads, and text ascenders.
    var renderPadding: CGFloat {
        switch self {
        case .rectangle(_, _, let lw), .ellipse(_, _, let lw), .line(_, _, _, _, let lw), .polyline(_, _, let lw), .brush(_, _, let lw):
            return lw + 4.0
        case .arrow(_, _, _, let lw):
            return max(16.0, lw * 5.0)
        case .mosaic(_, let bw, let bs):
            return bw * 0.5 + bs + 4.0
        case .solidMask(_, let bw, _):
            return bw * 0.5 + 4.0
        case .text(_, _, _, let fs):
            return max(6.0, fs * 0.35)
        case .emoji, .image:
            return 6.0
        }
    }

    /// Hit-tests `point` against this annotation (perimeter for hollow shapes, stroke for arrows/brushes, full box for text).
    func hitTest(point: CGPoint, tolerance: CGFloat = 8.0, precomputedBounds: CGRect? = nil) -> Bool {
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
            let f = nx * nx + ny * ny - 1.0
            let gx = 2.0 * dx / (rx * rx)
            let gy = 2.0 * dy / (ry * ry)
            let gradNorm = hypot(gx, gy)
            // Exact center of a tiny ellipse has zero gradient; accept if perimeter is within tolerance.
            guard gradNorm > 1e-6 else { return min(rx, ry) <= tol }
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
            let bounds = precomputedBounds ?? boundingRect()
            guard bounds.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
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
            let bounds = precomputedBounds ?? boundingRect()
            guard bounds.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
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
            let bounds = precomputedBounds ?? boundingRect()
            guard bounds.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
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

        case .emoji(let rawRect, let symbol):
            return !symbol.isEmpty && rawRect.standardized.insetBy(dx: -4, dy: -4).contains(point)
        case .image(let rect, _):
            return rect.standardized.insetBy(dx: -4, dy: -4).contains(point)
        case .text(_, let text, _, _):
            guard !text.isEmpty else { return false }
            let bounds = precomputedBounds ?? boundingRect()
            return bounds.insetBy(dx: -6, dy: -4).contains(point)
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
        case .rectangle(let rawRect, _, _), .emoji(let rawRect, _), .image(let rawRect, _):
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
    func adjustingHandle(_ handle: AnnotationHandle, to dragPoint: CGPoint, clampedTo bounds: CGRect? = nil) -> AnnotationItem {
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

        case .emoji(let rawRect, let symbol):
            let rect = rawRect.standardized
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
            var maxSize = CGFloat.greatestFiniteMagnitude
            if let clip = bounds?.standardized {
                let availX = direction.x < 0 ? max(0, anchor.x - clip.minX) : max(0, clip.maxX - anchor.x)
                let availY = direction.y < 0 ? max(0, anchor.y - clip.minY) : max(0, clip.maxY - anchor.y)
                maxSize = max(min(16, rect.width), min(availX, availY))
            }
            let size = min(maxSize, max(min(16, rect.width), projected))
            let origin = CGPoint(
                x: direction.x < 0 ? anchor.x - size : anchor.x,
                y: direction.y < 0 ? anchor.y - size : anchor.y
            )
            return .emoji(rect: CGRect(origin: origin, size: CGSize(width: size, height: size)), symbol: symbol)

        case .image(let rect, let asset):
            return .image(rect: ImageAnnotationGeometry.resizedRect(rect, handle: handle,
                                                                  dragPoint: dragPoint, within: bounds), asset: asset)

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
