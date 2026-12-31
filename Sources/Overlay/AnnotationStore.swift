import Cocoa

/// Single source of truth for committed annotations, their cached bounding rects,
/// z-ordered hit-test indices, and undo/redo history inside `CaptureOverlayView`.
@MainActor
final class AnnotationStore {
    enum UndoCommand {
        case add(AnnotationItem)
        case update(index: Int, from: AnnotationItem, to: AnnotationItem)
        case remove(index: Int, item: AnnotationItem)

        var affectsPrivacyMask: Bool {
            switch self {
            case .add(let item), .remove(_, let item):
                return item.isPrivacyMask
            case .update(_, let from, let to):
                return from.isPrivacyMask || to.isPrivacyMask
            }
        }

        var affectsSolidMask: Bool {
            switch self {
            case .add(let item), .remove(_, let item):
                if case .solidMask = item { return true }
                return false
            case .update(_, let from, let to):
                if case .solidMask = from { return true }
                if case .solidMask = to { return true }
                return false
            }
        }
    }

    private(set) var annotations: [AnnotationItem] = []
    private(set) var boundsCache: [CGRect] = []
    private(set) var undoStack: [UndoCommand] = []
    private(set) var redoStack: [UndoCommand] = []
    private var cachedZOrder: [Int] = []
    private var zOrderDirty = true

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var count: Int { annotations.count }
    var indices: Range<Int> { annotations.indices }

    var privacyMasks: [AnnotationItem] {
        annotations.filter(\.isPrivacyMask)
    }

    var solidMasks: [AnnotationItem] {
        annotations.filter {
            if case .solidMask = $0 { return true }
            return false
        }
    }

    var hasMosaics: Bool {
        annotations.contains {
            if case .mosaic = $0 { return true }
            return false
        }
    }

    subscript(index: Int) -> AnnotationItem {
        annotations[index]
    }

    /// Visual z-order matching `AnnotationRenderer.drawAnnotations`: ordinary marks on top,
    /// then solid masks, then pixel mosaics, with most recently created winning within each layer.
    /// Cached and only recomputed when `annotations` mutates (zero heap allocations during 120Hz hover).
    func orderedIndices() -> [Int] {
        if !zOrderDirty {
            return cachedZOrder
        }
        var result: [Int] = []
        result.reserveCapacity(annotations.count)
        for idx in annotations.indices.reversed() {
            if !annotations[idx].isPrivacyMask {
                result.append(idx)
            }
        }
        for idx in annotations.indices.reversed() {
            if case .solidMask = annotations[idx] {
                result.append(idx)
            }
        }
        for idx in annotations.indices.reversed() {
            if case .mosaic = annotations[idx] {
                result.append(idx)
            }
        }
        cachedZOrder = result
        zOrderDirty = false
        return result
    }

    func hitTestHandle(at pt: CGPoint, prioritizedIndex: Int?) -> (index: Int, handle: AnnotationHandle)? {
        if let hoveredIdx = prioritizedIndex,
           annotations.indices.contains(hoveredIdx),
           let handle = annotations[hoveredIdx].hitTestHandle(point: pt) {
            return (hoveredIdx, handle)
        }
        let hasValidCache = (boundsCache.count == annotations.count)
        for idx in orderedIndices() {
            if hasValidCache && !boundsCache[idx].insetBy(dx: -24, dy: -24).contains(pt) {
                continue
            }
            if let handle = annotations[idx].hitTestHandle(point: pt) {
                return (idx, handle)
            }
        }
        return nil
    }

    func hitTestAnnotation(at pt: CGPoint) -> Int? {
        let hasValidCache = (boundsCache.count == annotations.count)
        for idx in orderedIndices() {
            let cached: CGRect? = hasValidCache ? boundsCache[idx] : nil
            if let b = cached, !b.insetBy(dx: -24, dy: -24).contains(pt) {
                continue
            }
            if annotations[idx].hitTest(point: pt, precomputedBounds: cached) {
                return idx
            }
        }
        return nil
    }

    func replaceAll(_ items: [AnnotationItem]) {
        annotations = items
        boundsCache = items.map { $0.boundingRect() }
        zOrderDirty = true
    }

    func commitNew(_ item: AnnotationItem) {
        annotations.append(item)
        boundsCache.append(item.boundingRect())
        undoStack.append(.add(item))
        redoStack.removeAll()
        zOrderDirty = true
    }

    func setTransient(_ item: AnnotationItem, at index: Int) {
        guard annotations.indices.contains(index) else { return }
        annotations[index] = item
        if boundsCache.indices.contains(index) {
            boundsCache[index] = item.boundingRect()
        }
    }

    @discardableResult
    func commitUpdate(at index: Int, from original: AnnotationItem, to updated: AnnotationItem) -> Bool {
        guard annotations.indices.contains(index) else { return false }
        annotations[index] = updated
        if boundsCache.indices.contains(index) {
            boundsCache[index] = updated.boundingRect()
        }
        zOrderDirty = true
        guard updated != original else { return false }
        undoStack.append(.update(index: index, from: original, to: updated))
        redoStack.removeAll()
        return true
    }

    @discardableResult
    func remove(at index: Int) -> AnnotationItem? {
        guard annotations.indices.contains(index) else { return nil }
        let removed = annotations.remove(at: index)
        if boundsCache.indices.contains(index) {
            boundsCache.remove(at: index)
        }
        undoStack.append(.remove(index: index, item: removed))
        redoStack.removeAll()
        zOrderDirty = true
        return removed
    }

    func undo() -> UndoCommand? {
        guard let cmd = undoStack.popLast() else { return nil }
        switch cmd {
        case .add:
            guard !annotations.isEmpty else { return nil }
            annotations.removeLast()
            if !boundsCache.isEmpty { boundsCache.removeLast() }
        case .update(let index, let from, _):
            if annotations.indices.contains(index) {
                annotations[index] = from
                if boundsCache.indices.contains(index) {
                    boundsCache[index] = from.boundingRect()
                }
            }
        case .remove(let index, let item):
            let clampedIdx = max(0, min(index, annotations.count))
            annotations.insert(item, at: clampedIdx)
            let cacheIdx = max(0, min(clampedIdx, boundsCache.count))
            boundsCache.insert(item.boundingRect(), at: cacheIdx)
        }
        redoStack.append(cmd)
        zOrderDirty = true
        return cmd
    }

    func redo() -> UndoCommand? {
        guard let cmd = redoStack.popLast() else { return nil }
        switch cmd {
        case .add(let item):
            annotations.append(item)
            boundsCache.append(item.boundingRect())
        case .update(let index, _, let to):
            if annotations.indices.contains(index) {
                annotations[index] = to
                if boundsCache.indices.contains(index) {
                    boundsCache[index] = to.boundingRect()
                }
            }
        case .remove(let index, _):
            if annotations.indices.contains(index) {
                annotations.remove(at: index)
            }
            if boundsCache.indices.contains(index) {
                boundsCache.remove(at: index)
            }
        }
        undoStack.append(cmd)
        zOrderDirty = true
        return cmd
    }

    func clear() {
        annotations.removeAll()
        boundsCache.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        cachedZOrder.removeAll()
        zOrderDirty = true
    }
}
