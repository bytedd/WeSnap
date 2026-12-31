import Cocoa
import Vision

struct OCRTextBox {
    let text: String
    /// Normalized Vision bounding box (origin bottom-left, values in 0...1)
    let boundingBox: CGRect
}

struct OCRCharBox {
    let character: Character
    /// Normalized Vision bounding box (origin bottom-left, values in 0...1)
    let boundingBox: CGRect
}

/// Thread-safe lazy storage for per-character bounding boxes.
/// Defers `VNRecognizedText.boundingBox(for:)` Obj-C calls until a line is actually
/// hovered or drag-selected (turning ~1,500 upfront Vision calls into 0 upfront calls).
final class OCRCharBoxStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedBoxes: [OCRCharBox]?
    private let text: String
    private let sourceLineBox: CGRect
    private var candidate: VNRecognizedText?
    private var parentStorage: OCRCharBoxStorage?
    private let normalizedCrop: CGRect?

    init(precomputed: [OCRCharBox], text: String, lineBox: CGRect) {
        self.cachedBoxes = precomputed
        self.text = text
        self.sourceLineBox = lineBox
        self.candidate = nil
        self.parentStorage = nil
        self.normalizedCrop = nil
    }

    init(candidate: VNRecognizedText, text: String, lineBox: CGRect) {
        self.cachedBoxes = nil
        self.text = text
        self.sourceLineBox = lineBox
        self.candidate = candidate
        self.parentStorage = nil
        self.normalizedCrop = nil
    }

    init(remapping parent: OCRCharBoxStorage, toNormalizedCrop crop: CGRect, text: String, remappedLineBox: CGRect) {
        self.cachedBoxes = nil
        self.text = text
        self.sourceLineBox = remappedLineBox
        self.candidate = nil
        self.parentStorage = parent
        self.normalizedCrop = crop
    }

    var isMaterialized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedBoxes != nil
    }

    func resolve() -> [OCRCharBox] {
        lock.lock()
        if let existing = cachedBoxes {
            lock.unlock()
            return existing
        }
        let parent = parentStorage
        let crop = normalizedCrop
        if let parent = parent, let crop = crop {
            lock.unlock()
            let parentBoxes = parent.resolve()
            let resolved = parentBoxes.map { cb in
                let remapped = OCRTextSelectionHelper.remapRect(cb.boundingBox, toNormalizedCrop: crop)
                return OCRCharBox(character: cb.character, boundingBox: remapped)
            }
            lock.lock()
            if cachedBoxes == nil {
                cachedBoxes = resolved
                candidate = nil
                parentStorage = nil
            }
            let out = cachedBoxes ?? resolved
            lock.unlock()
            return out
        }

        // Hold lock while calling VNRecognizedText.boundingBox(for:) to prevent concurrent Obj-C access
        defer { lock.unlock() }
        if let existing = cachedBoxes {
            return existing
        }
        let cand = candidate
        let sourceText = cand?.string ?? text
        var boxes: [OCRCharBox] = []
        boxes.reserveCapacity(sourceText.count)
        let totalCount = max(1, sourceText.count)
        let fallbackW = sourceLineBox.width / CGFloat(totalCount)
        var idx = sourceText.startIndex
        var pos = 0
        while idx < sourceText.endIndex {
            let next = sourceText.index(after: idx)
            let ch = sourceText[idx]
            let rawBox = (try? cand?.boundingBox(for: idx..<next))?.boundingBox
            let fallbackX = sourceLineBox.minX + CGFloat(pos) * fallbackW
            let box = OCRTextSelectionHelper.sanitizedCharBox(
                rawBox,
                fallbackX: fallbackX,
                fallbackW: fallbackW,
                lineBox: sourceLineBox
            )
            boxes.append(OCRCharBox(character: ch, boundingBox: box))
            idx = next
            pos += 1
        }
        cachedBoxes = boxes
        candidate = nil
        parentStorage = nil
        return boxes
    }
}

struct OCRRecognizedLine: Sendable {
    let text: String
    /// Normalized Vision bounding box (origin bottom-left, values in 0...1)
    let boundingBox: CGRect
    let storage: OCRCharBoxStorage

    var charBoxes: [OCRCharBox] { storage.resolve() }
    var hasMaterializedCharBoxes: Bool { storage.isMaterialized }

    init(text: String, boundingBox: CGRect, charBoxes: [OCRCharBox]) {
        self.text = text
        self.boundingBox = boundingBox
        self.storage = OCRCharBoxStorage(precomputed: charBoxes, text: text, lineBox: boundingBox)
    }

    init(text: String, boundingBox: CGRect, lazyCandidate: VNRecognizedText) {
        self.text = text
        self.boundingBox = boundingBox
        self.storage = OCRCharBoxStorage(candidate: lazyCandidate, text: text, lineBox: boundingBox)
    }

    init(text: String, boundingBox: CGRect, storage: OCRCharBoxStorage) {
        self.text = text
        self.boundingBox = boundingBox
        self.storage = storage
    }
}

/// Cooperative cancellation token for in-flight Vision OCR requests.
final class OCRRequestToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    private weak var activeRequest: VNRecognizeTextRequest?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func attach(_ request: VNRecognizeTextRequest) {
        lock.lock()
        let alreadyCancelled = _isCancelled
        if !alreadyCancelled {
            activeRequest = request
        }
        lock.unlock()
        if alreadyCancelled {
            request.cancel()
        }
    }

    func cancel() {
        lock.lock()
        _isCancelled = true
        let req = activeRequest
        activeRequest = nil
        lock.unlock()
        req?.cancel()
    }
}

enum OCRPriority {
    case interactive
    case background
}
