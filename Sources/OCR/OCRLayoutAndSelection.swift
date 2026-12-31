import Cocoa

/// Single source of truth for grouping Vision bounding boxes into visual horizontal rows.
enum OCRLineGrouper {
    static let sameLineHeightRatio: CGFloat = 0.55

    static func areOnSameVisualLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let avgH = max(0.008, (a.height + b.height) * 0.5)
        return abs(a.midY - b.midY) <= avgH * sameLineHeightRatio
    }

    /// Two-phase strict-weak-ordering visual-row bucketing:
    /// 1) Sort top-to-bottom by `midY` descending (with deterministic `minX` tie-breaker).
    /// 2) Group consecutive items into rows using row-anchor proximity, then sort each row left-to-right by `minX`.
    static func groupIntoVisualRows<T>(_ items: [T], box: (T) -> CGRect) -> [[T]] {
        guard !items.isEmpty else { return [] }
        let sortedByY = items.sorted { a, b in
            let ra = box(a)
            let rb = box(b)
            if ra.midY != rb.midY {
                return ra.midY > rb.midY
            }
            return ra.minX < rb.minX
        }
        var rows: [[T]] = []
        var rowAnchors: [CGRect] = []
        for item in sortedByY {
            let itemBox = box(item)
            if let anchor = rowAnchors.last, areOnSameVisualLine(anchor, itemBox) {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
                rowAnchors.append(itemBox)
            }
        }
        for i in 0..<rows.count {
            rows[i].sort { box($0).minX < box($1).minX }
        }
        return rows
    }
}

/// Pure layout formatting & CJK-aware line merging helpers for OCR text results.
enum OCRLayoutFormatter {
    static func nonWhitespaceCharacterCount(in text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    static func sortLinesInReadingOrder(_ lines: [OCRRecognizedLine]) -> [OCRRecognizedLine] {
        guard lines.count > 1 else { return lines }
        let rows = OCRLineGrouper.groupIntoVisualRows(lines, box: \.boundingBox)
        var result: [OCRRecognizedLine] = []
        result.reserveCapacity(lines.count)
        for row in rows {
            result.append(contentsOf: row)
        }
        return result
    }

    /// Formats recognized text boxes while preserving the visual layout of the source screenshot:
    /// - Groups fragments on the same horizontal line and preserves column spacing
    /// - Preserves leading indentation (ideal for code, YAML, bullet lists, and chat logs)
    /// - Inserts blank lines when vertical paragraph gaps exceed normal line spacing
    static func formatLayoutPreserving(_ boxes: [OCRTextBox]) -> String {
        let valid = boxes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !valid.isEmpty else { return "" }

        let lines = OCRLineGrouper.groupIntoVisualRows(valid, box: \.boundingBox)

        // Estimate global left margin and median character width / line height.
        // Low floor (0.0008 / 0.0015) preserves code indentation and column alignment on 4K/5K displays.
        let globalMinX = valid.map { $0.boundingBox.minX }.min() ?? 0
        let charWidths: [CGFloat] = valid.compactMap { b in
            let len = CGFloat(max(1, b.text.count))
            let w = b.boundingBox.width / len
            return w > 0.0008 ? w : nil
        }.sorted()
        let heights = valid.map { $0.boundingBox.height }.sorted()
        let medianLineH: CGFloat = heights.isEmpty ? 0.03 : heights[heights.count / 2]
        let medianCharW: CGFloat = charWidths.isEmpty ? max(0.004, medianLineH * 0.45) : charWidths[charWidths.count / 2]
        let charUnit = max(0.0015, medianCharW)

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
            let indentSpaces = min(24, Int((indentDelta / charUnit).rounded()))
            var rowText = indentSpaces >= 2 ? String(repeating: " ", count: indentSpaces) : ""

            for (idx, box) in line.enumerated() {
                if idx > 0 {
                    let prevBox = line[idx - 1].boundingBox
                    let gapX = max(0, box.boundingBox.minX - prevBox.maxX)
                    let gapSpaces = max(1, min(12, Int((gapX / charUnit).rounded())))
                    rowText += String(repeating: " ", count: gapSpaces)
                }
                rowText += box.text
            }
            outputLines.append(rowText)
        }

        return outputLines.joined(separator: "\n")
    }

    /// Merges line breaks smartly: joins adjacent CJK/full-width lines without inserting spurious spaces,
    /// while inserting a single space across Latin/ASCII word boundaries.
    static func mergeWrappedLines(_ text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        var result = lines[0]
        for next in lines.dropFirst() {
            if let prevLast = result.unicodeScalars.last,
               let nextFirst = next.unicodeScalars.first,
               isCJKOrFullWidth(prevLast) || isCJKOrFullWidth(nextFirst) {
                result += next
            } else {
                result += " " + next
            }
        }
        return result
    }

    private static func isCJKOrFullWidth(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, // CJK punctuation
             0x3040...0x30FF, // Hiragana & Katakana
             0x3400...0x4DBF, // CJK Ext A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF00...0xFFEF: // Halfwidth and Fullwidth Forms
            return true
        default:
            return false
        }
    }
}

/// Pure geometry helper for Apple Live-Text-style direct hover & drag-selection on screenshot images.
enum OCRTextSelectionHelper {
    /// Sanitizes a Vision per-character bounding box against its parent `lineBox`.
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
                let sameVisualLine = OCRLineGrouper.areOnSameVisualLine(previous, selected.box)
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
            let clampedWidth = min(max(0, 1.0 - minX), max(0.001, maxX - minX))
            let tightBox = CGRect(x: minX, y: remappedLineY.minY, width: clampedWidth, height: remappedLineY.height)
            result.append(OCRRecognizedLine(text: keptText, boundingBox: tightBox, charBoxes: keptChars))
        }
        return result
    }
}
