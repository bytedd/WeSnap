import Cocoa
import CoreML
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
    fileprivate let storage: OCRCharBoxStorage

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

    fileprivate init(text: String, boundingBox: CGRect, storage: OCRCharBoxStorage) {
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

/// Pure geometry helper for Apple Live-Text-style direct hover & drag-selection on screenshot images.
enum OCRTextSelectionHelper {
    /// Sanitizes a Vision per-character bounding box against its parent `lineBox`.
    /// Apple's `VNRecognizedText.boundingBox(for:)` occasionally returns degenerate/out-of-line rects
    /// (e.g. `maxY = 1.0` or zero-width on spaces/punctuation in mixed CJK+ASCII lines).
    /// Clamping Y/height to `lineBox` guarantees crisp uniform highlights that never escape the line.
    static func sanitizedCharBox(_ rawBox: CGRect?, fallbackX: CGFloat, fallbackW: CGFloat, lineBox: CGRect) -> CGRect {
        let safeFallback = CGRect(
            x: max(lineBox.minX, min(lineBox.maxX, fallbackX)),
            y: lineBox.minY,
            width: max(0.001, min(lineBox.width, fallbackW)),
            height: lineBox.height
        )
        guard let raw = rawBox,
              !raw.isNull, !raw.isEmpty, !raw.isInfinite,
              raw.origin.x.isFinite, raw.origin.y.isFinite,
              raw.size.width.isFinite, raw.size.height.isFinite,
              raw.width > 0.0002, raw.width <= lineBox.width + 0.02,
              raw.minX >= lineBox.minX - 0.02, raw.maxX <= lineBox.maxX + 0.02,
              raw.minY >= lineBox.minY - lineBox.height * 1.5,
              raw.maxY <= lineBox.maxY + lineBox.height * 1.5 else {
            return safeFallback
        }
        let clampedMaxX = max(lineBox.minX, min(lineBox.maxX, raw.maxX))
        let clampedMinX = max(lineBox.minX, min(clampedMaxX, raw.minX))
        let width = max(0.0005, min(lineBox.maxX - clampedMinX, clampedMaxX - clampedMinX))
        return CGRect(x: clampedMinX, y: lineBox.minY, width: width, height: lineBox.height)
    }

    /// Returns the index of the first recognized line hit by `normPt` (Vision bottom-left 0...1 coords).
    static func hitTestLine(at normPt: CGPoint, in lines: [OCRRecognizedLine], padX: CGFloat = 0.012, padY: CGFloat = 0.012) -> Int? {
        for (idx, line) in lines.enumerated() {
            let expanded = line.boundingBox.insetBy(dx: -padX, dy: -padY)
            if expanded.contains(normPt) {
                return idx
            }
        }
        return nil
    }

    /// Finds the nearest `(lineIndex, charIndex)` to a normalized point in Vision bottom-left coordinates.
    static func nearestCharPosition(to normPt: CGPoint, in lines: [OCRRecognizedLine]) -> (line: Int, char: Int)? {
        guard !lines.isEmpty else { return nil }
        var bestLine = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (li, line) in lines.enumerated() {
            let r = line.boundingBox
            let dx = max(0, max(r.minX - normPt.x, normPt.x - r.maxX))
            let dy = max(0, max(r.minY - normPt.y, normPt.y - r.maxY))
            let dist = hypot(dx, dy * 3.0)
            if dist < bestDist {
                bestDist = dist
                bestLine = li
            }
        }
        let chars = lines[bestLine].charBoxes
        guard !chars.isEmpty else { return (bestLine, 0) }

        var bestChar = 0
        var bestXDist = CGFloat.greatestFiniteMagnitude
        for (ci, cb) in chars.enumerated() {
            let d = abs(normPt.x - cb.boundingBox.midX)
            if d < bestXDist {
                bestXDist = d
                bestChar = ci
            }
        }
        return (bestLine, bestChar)
    }

    /// Computes selected text and per-line normalized highlight rects between `startNorm` and `endNorm`.
    static func selection(in lines: [OCRRecognizedLine], from startNorm: CGPoint, to endNorm: CGPoint) -> (text: String, rects: [CGRect]) {
        guard !lines.isEmpty,
              let p1 = nearestCharPosition(to: startNorm, in: lines),
              let p2 = nearestCharPosition(to: endNorm, in: lines) else {
            return ("", [])
        }

        let startPos: (line: Int, char: Int)
        let endPos: (line: Int, char: Int)
        if p1.line < p2.line || (p1.line == p2.line && p1.char <= p2.char) {
            startPos = p1
            endPos = p2
        } else {
            startPos = p2
            endPos = p1
        }

        var selectedLines: [(text: String, box: CGRect)] = []
        var highlightRects: [CGRect] = []

        for li in startPos.line...endPos.line {
            let line = lines[li]
            let lineBox = line.boundingBox
            let chars = line.charBoxes
            guard !chars.isEmpty else { continue }
            let lo = (li == startPos.line) ? max(0, min(chars.count - 1, startPos.char)) : 0
            let hi = (li == endPos.line) ? max(0, min(chars.count - 1, endPos.char)) : (chars.count - 1)
            guard lo <= hi else { continue }

            var lineStr = ""
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            for ci in lo...hi {
                lineStr.append(chars[ci].character)
                let cb = chars[ci].boundingBox
                if cb.minX.isFinite && cb.maxX.isFinite {
                    minX = min(minX, cb.minX)
                    maxX = max(maxX, cb.maxX)
                }
            }
            if !lineStr.isEmpty {
                selectedLines.append((lineStr, lineBox))
            }
            if minX <= maxX {
                let clampedMaxX = max(lineBox.minX, min(lineBox.maxX, maxX))
                let clampedMinX = max(lineBox.minX, min(clampedMaxX, minX))
                let width = max(0.0005, min(lineBox.maxX - clampedMinX, clampedMaxX - clampedMinX))
                highlightRects.append(CGRect(x: clampedMinX, y: lineBox.minY, width: width, height: lineBox.height))
            }
        }

        var joined = ""
        var previousBox: CGRect?
        for selected in selectedLines {
            if let previous = previousBox {
                let avgHeight = max(0.008, (previous.height + selected.box.height) * 0.5)
                let sameVisualLine = abs(previous.midY - selected.box.midY) <= avgHeight * 0.55
                joined += sameVisualLine ? " " : "\n"
            }
            joined += selected.text
            previousBox = selected.box
        }
        return (joined, highlightRects)
    }

    /// Remaps a rect from full-image normalized coords (0...1) into a sub-crop's normalized coords (0...1).
    static func remapRect(_ rect: CGRect, toNormalizedCrop crop: CGRect) -> CGRect {
        let cw = max(0.0001, crop.width)
        let ch = max(0.0001, crop.height)
        let rawMaxX = max(0, min(1, (rect.maxX - crop.minX) / cw))
        let minX = max(0, min(rawMaxX, (rect.minX - crop.minX) / cw))
        let rawMaxY = max(0, min(1, (rect.maxY - crop.minY) / ch))
        let minY = max(0, min(rawMaxY, (rect.minY - crop.minY) / ch))
        return CGRect(
            x: minX,
            y: minY,
            width: min(1 - minX, max(0.0005, rawMaxX - minX)),
            height: min(1 - minY, max(0.0005, rawMaxY - minY))
        )
    }

    /// Filters and remaps full-capture OCR lines into a normalized selection crop in O(N) (<0.2 ms)
    /// so moving/resizing selectionRect never triggers redundant Vision inference.
    static func filterLines(_ lines: [OCRRecognizedLine], toNormalizedCrop rawCrop: CGRect) -> [OCRRecognizedLine] {
        let crop = rawCrop.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !lines.isEmpty, !crop.isNull, crop.width > 0.001, crop.height > 0.001 else { return [] }

        var result: [OCRRecognizedLine] = []
        let tol: CGFloat = 0.002
        let expandedCrop = crop.insetBy(dx: -tol, dy: -tol)

        for line in lines {
            let lb = line.boundingBox
            let inter = lb.intersection(crop)
            guard !inter.isNull, inter.width > 0.0005, inter.height > 0.0005 else { continue }

            // Fast path: line is completely inside crop -> preserve lazy charBoxes without materializing
            if expandedCrop.contains(lb) {
                let remappedLineBox = remapRect(lb, toNormalizedCrop: crop)
                let remappedStorage = OCRCharBoxStorage(
                    remapping: line.storage,
                    toNormalizedCrop: crop,
                    text: line.text,
                    remappedLineBox: remappedLineBox
                )
                result.append(OCRRecognizedLine(text: line.text, boundingBox: remappedLineBox, storage: remappedStorage))
                continue
            }

            // Partial intersection: require vertical center inside crop, then keep only chars inside crop
            guard lb.midY >= crop.minY && lb.midY <= crop.maxY else { continue }
            let allChars = line.charBoxes
            var keptChars: [OCRCharBox] = []
            var keptText = ""
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            for cb in allChars {
                let cx = cb.boundingBox.midX
                if cx >= crop.minX && cx <= crop.maxX {
                    let remapped = remapRect(cb.boundingBox, toNormalizedCrop: crop)
                    keptChars.append(OCRCharBox(character: cb.character, boundingBox: remapped))
                    keptText.append(cb.character)
                    minX = min(minX, remapped.minX)
                    maxX = max(maxX, remapped.maxX)
                }
            }
            let trimmed = keptText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !keptChars.isEmpty, minX <= maxX else { continue }
            let remappedLineY = remapRect(lb, toNormalizedCrop: crop)
            let tightBox = CGRect(x: minX, y: remappedLineY.minY, width: max(0.001, maxX - minX), height: remappedLineY.height)
            result.append(OCRRecognizedLine(text: keptText, boundingBox: tightBox, charBoxes: keptChars))
        }
        return result
    }
}

enum OCRPriority {
    case interactive
    case background
}

final class OCREngine: @unchecked Sendable {
    static let shared = OCREngine()
    /// Separate serial queues so background full-screen speculative OCR never head-of-line blocks
    /// interactive selection or side-panel OCR requests.
    private let interactiveQueue = DispatchQueue(label: "com.wesnap.ocr.interactive", qos: .userInitiated)
    private let backgroundQueue = DispatchQueue(label: "com.wesnap.ocr.background", qos: .utility)
    private init() {}

    /// Counts visible grapheme clusters for the OCR status line, excluding layout-only whitespace
    /// inserted for indentation, column alignment and paragraph breaks.
    static func nonWhitespaceCharacterCount(in text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    /// Formats recognized text boxes while preserving the visual layout of the source screenshot:
    /// - Groups fragments on the same horizontal line and preserves column spacing
    /// - Preserves leading indentation (ideal for code, YAML, bullet lists, and chat logs)
    /// - Inserts blank lines when vertical paragraph gaps exceed normal line spacing
    static func formatLayoutPreserving(_ boxes: [OCRTextBox]) -> String {
        let valid = boxes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !valid.isEmpty else { return "" }

        // 1. Sort top-to-bottom (higher midY first in Vision's bottom-left coords)
        let sortedByY = valid.sorted { $0.boundingBox.midY > $1.boundingBox.midY }

        // 2. Group into visual lines based on vertical overlap / center proximity
        var lines: [[OCRTextBox]] = []
        for box in sortedByY {
            if var lastLine = lines.last {
                let ref = lastLine[0].boundingBox
                let avgH = max(0.008, (ref.height + box.boundingBox.height) * 0.5)
                let sameLine = abs(ref.midY - box.boundingBox.midY) <= avgH * 0.58
                if sameLine {
                    lastLine.append(box)
                    lines[lines.count - 1] = lastLine
                    continue
                }
            }
            lines.append([box])
        }

        // Sort fragments left-to-right within each line
        for i in 0..<lines.count {
            lines[i].sort { $0.boundingBox.minX < $1.boundingBox.minX }
        }

        // Estimate global left margin and median character width / line height
        let globalMinX = valid.map { $0.boundingBox.minX }.min() ?? 0
        let charWidths: [CGFloat] = valid.compactMap { b in
            let len = CGFloat(max(1, b.text.count))
            let w = b.boundingBox.width / len
            return w > 0.002 ? w : nil
        }.sorted()
        let medianCharW: CGFloat = charWidths.isEmpty ? 0.012 : charWidths[charWidths.count / 2]

        let heights = valid.map { $0.boundingBox.height }.sorted()
        let medianLineH: CGFloat = heights.isEmpty ? 0.03 : heights[heights.count / 2]

        // Estimate normal line-to-line step
        var gaps: [CGFloat] = []
        if lines.count >= 2 {
            for i in 1..<lines.count {
                let prevY = lines[i - 1].map { $0.boundingBox.midY }.reduce(0, +) / CGFloat(lines[i - 1].count)
                let currY = lines[i].map { $0.boundingBox.midY }.reduce(0, +) / CGFloat(lines[i].count)
                let dy = prevY - currY
                if dy > 0 { gaps.append(dy) }
            }
        }
        gaps.sort()
        // Use lower-median gap so a single large paragraph break doesn't inflate normalLineStep
        let normalLineStep: CGFloat = gaps.isEmpty ? (medianLineH * 1.35) : gaps[(gaps.count - 1) / 2]

        // 3. Assemble formatted output
        var outputLines: [String] = []
        var prevLineMidY: CGFloat?

        for line in lines {
            let lineMidY = line.map { $0.boundingBox.midY }.reduce(0, +) / CGFloat(line.count)
            if let prevY = prevLineMidY {
                let dy = prevY - lineMidY
                if dy > max(normalLineStep * 1.55, medianLineH * 1.9) {
                    outputLines.append("") // Preserve paragraph / block break
                }
            }
            prevLineMidY = lineMidY

            // Leading indentation relative to globalMinX
            let firstMinX = line[0].boundingBox.minX
            let indentDelta = max(0, firstMinX - globalMinX)
            let indentSpaces = min(24, Int((indentDelta / max(0.005, medianCharW)).rounded()))
            var rowText = indentSpaces >= 2 ? String(repeating: " ", count: indentSpaces) : ""

            for (idx, box) in line.enumerated() {
                if idx > 0 {
                    let prevBox = line[idx - 1].boundingBox
                    let gapX = max(0, box.boundingBox.minX - prevBox.maxX)
                    let gapSpaces = max(1, min(12, Int((gapX / max(0.005, medianCharW)).rounded())))
                    rowText += String(repeating: " ", count: gapSpaces)
                }
                rowText += box.text
            }
            outputLines.append(rowText)
        }

        return outputLines.joined(separator: "\n")
    }

    /// Shared Vision execution pipeline with unified language configuration, cooperative cancellation,
    /// guaranteed single-callback delivery, and clean fresh-request CPU fallback on macOS 14+.
    private func performVisionTextRequest(
        on cgImage: CGImage,
        token: OCRRequestToken? = nil,
        priority: OCRPriority = .interactive,
        completion: @escaping @Sendable (Result<[VNRecognizedTextObservation], Error>) -> Void
    ) {
        let queue = (priority == .background) ? backgroundQueue : interactiveQueue
        queue.async {
            guard token?.isCancelled != true else { return }

            func makeRequest(computeDevice: MLComputeDevice? = nil) -> VNRecognizeTextRequest {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = true
                req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                if let device = computeDevice {
                    req.setComputeDevice(device, for: .main)
                }
                return req
            }

            let primaryRequest = makeRequest()
            token?.attach(primaryRequest)
            guard token?.isCancelled != true else { return }

            do {
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try handler.perform([primaryRequest])
                guard token?.isCancelled != true else { return }
                let observations = primaryRequest.results ?? []
                completion(.success(observations))
                return
            } catch let primaryError {
                guard token?.isCancelled != true else { return }
                guard let cpuDevice = MLComputeDevice.allComputeDevices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) else {
                    completion(.failure(primaryError))
                    return
                }

                let cpuRequest = makeRequest(computeDevice: cpuDevice)
                token?.attach(cpuRequest)
                guard token?.isCancelled != true else { return }
                do {
                    let fallbackHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    try fallbackHandler.perform([cpuRequest])
                    guard token?.isCancelled != true else { return }
                    let observations = cpuRequest.results ?? []
                    completion(.success(observations))
                } catch {
                    guard token?.isCancelled != true else { return }
                    completion(.failure(error))
                }
            }
        }
    }

    /// Runs offline macOS Vision OCR (Chinese Simplified/Traditional + English) on a CGImage,
    /// preserving the visual layout (indentation, line grouping, column gaps, paragraph breaks).
    @discardableResult
    func recognizeText(
        in cgImage: CGImage,
        token: OCRRequestToken? = nil,
        completion: @escaping @Sendable @MainActor (Result<String, Error>) -> Void
    ) -> OCRRequestToken {
        let activeToken = token ?? OCRRequestToken()
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !activeToken.isCancelled else { return }
                    completion(.success(""))
                }
            }
            return activeToken
        }
        performVisionTextRequest(on: cgImage, token: activeToken) { result in
            guard !activeToken.isCancelled else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.failure(error))
                    }
                }
            case .success(let observations):
                let boxes: [OCRTextBox] = observations.compactMap { obs in
                    guard let str = obs.topCandidates(1).first?.string else { return nil }
                    return OCRTextBox(text: str, boundingBox: obs.boundingBox)
                }
                let formatted = Self.formatLayoutPreserving(boxes)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.success(formatted))
                    }
                }
            }
        }
        return activeToken
    }

    /// Runs offline Vision OCR and returns lazily-indexed lines (0 upfront per-char Vision calls)
    /// sorted in natural reading order (top-to-bottom, left-to-right) for direct Live-Text drag selection.
    @discardableResult
    func recognizeTextLayout(
        in cgImage: CGImage,
        token: OCRRequestToken? = nil,
        priority: OCRPriority = .interactive,
        completion: @escaping @Sendable @MainActor (Result<[OCRRecognizedLine], Error>) -> Void
    ) -> OCRRequestToken {
        let activeToken = token ?? OCRRequestToken()
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !activeToken.isCancelled else { return }
                    completion(.success([]))
                }
            }
            return activeToken
        }
        performVisionTextRequest(on: cgImage, token: activeToken, priority: priority) { result in
            guard !activeToken.isCancelled else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.failure(error))
                    }
                }
            case .success(let observations):
                var lines: [OCRRecognizedLine] = []
                lines.reserveCapacity(observations.count)
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let str = candidate.string
                    guard !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    lines.append(OCRRecognizedLine(text: str, boundingBox: obs.boundingBox, lazyCandidate: candidate))
                }
                // Two-phase strict-weak-ordering sort:
                // 1) Sort by midY descending (transitive)
                // 2) Bucket into visual rows, then sort each row left-to-right by minX
                let orderedLines = Self.sortLinesInReadingOrder(lines)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !activeToken.isCancelled else { return }
                        completion(.success(orderedLines))
                    }
                }
            }
        }
        return activeToken
    }

    /// Two-phase reading-order sort that strictly obeys strict weak ordering (no non-transitive cycles):
    /// Phase 1: sort top-to-bottom by `midY` descending (with deterministic `minX` tie-breaker).
    /// Phase 2: bucket consecutive boxes into visual rows using row-anchor Y, then sort each row left-to-right by `minX`.
    static func sortLinesInReadingOrder(_ lines: [OCRRecognizedLine]) -> [OCRRecognizedLine] {
        guard lines.count > 1 else { return lines }
        let byY = lines.sorted { a, b in
            if a.boundingBox.midY != b.boundingBox.midY {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        var rows: [[OCRRecognizedLine]] = []
        for item in byY {
            if var lastRow = rows.last, let anchor = lastRow.first {
                let avgH = max(0.008, (anchor.boundingBox.height + item.boundingBox.height) * 0.5)
                if abs(anchor.boundingBox.midY - item.boundingBox.midY) <= avgH * 0.55 {
                    lastRow.append(item)
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append([item])
        }
        var result: [OCRRecognizedLine] = []
        result.reserveCapacity(lines.count)
        for row in rows {
            result.append(contentsOf: row.sorted { $0.boundingBox.minX < $1.boundingBox.minX })
        }
        return result
    }
}
