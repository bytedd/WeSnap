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

struct OCRRecognizedLine {
    let text: String
    /// Normalized Vision bounding box (origin bottom-left, values in 0...1)
    let boundingBox: CGRect
    let charBoxes: [OCRCharBox]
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
        let clampedMinX = max(lineBox.minX, min(lineBox.maxX, raw.minX))
        let clampedMaxX = max(clampedMinX + 0.001, min(lineBox.maxX, raw.maxX))
        return CGRect(x: clampedMinX, y: lineBox.minY, width: clampedMaxX - clampedMinX, height: lineBox.height)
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

        var selectedLines: [String] = []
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
                selectedLines.append(lineStr)
            }
            if minX <= maxX {
                let clampedMinX = max(lineBox.minX, min(lineBox.maxX, minX))
                let clampedMaxX = max(clampedMinX + 0.001, min(lineBox.maxX, maxX))
                highlightRects.append(CGRect(x: clampedMinX, y: lineBox.minY, width: clampedMaxX - clampedMinX, height: lineBox.height))
            }
        }

        return (selectedLines.joined(separator: "\n"), highlightRects)
    }
}

final class OCREngine {
    static let shared = OCREngine()
    private let ocrQueue = DispatchQueue(label: "com.wesnap.ocr", qos: .userInitiated)
    private init() {}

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

    /// Runs offline macOS Vision OCR (Chinese Simplified/Traditional + English) on a CGImage,
    /// preserving the visual layout (indentation, line grouping, column gaps, paragraph breaks).
    func recognizeText(in cgImage: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async { completion(.success("")) }
            return
        }
        ocrQueue.async {
            let request = VNRecognizeTextRequest { req, error in
                if let error = error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                let boxes: [OCRTextBox] = observations.compactMap { obs in
                    guard let str = obs.topCandidates(1).first?.string else { return nil }
                    return OCRTextBox(text: str, boundingBox: obs.boundingBox)
                }
                let formatted = Self.formatLayoutPreserving(boxes)
                DispatchQueue.main.async {
                    completion(.success(formatted))
                }
            }

            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                // Automatic CPU fallback using macOS 14+ MLComputeDevice API
                if let cpuDevice = MLComputeDevice.allComputeDevices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(cpuDevice, for: .main)
                }
                do {
                    try handler.perform([request])
                } catch {
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    /// Runs offline Vision OCR and extracts per-character normalized bounding boxes
    /// sorted in natural reading order (top-to-bottom, left-to-right) for direct Live-Text drag selection.
    func recognizeTextLayout(in cgImage: CGImage, completion: @escaping (Result<[OCRRecognizedLine], Error>) -> Void) {
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            DispatchQueue.main.async { completion(.success([])) }
            return
        }
        ocrQueue.async {
            let request = VNRecognizeTextRequest { req, error in
                if let error = error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                var lines: [OCRRecognizedLine] = []
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let str = candidate.string
                    guard !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let lineBox = obs.boundingBox
                    var charBoxes: [OCRCharBox] = []
                    let totalCount = max(1, str.count)
                    let fallbackW = lineBox.width / CGFloat(totalCount)
                    var idx = str.startIndex
                    var pos = 0
                    while idx < str.endIndex {
                        let next = str.index(after: idx)
                        let ch = str[idx]
                        let rawBox = (try? candidate.boundingBox(for: idx..<next))?.boundingBox
                        let fallbackX = lineBox.minX + CGFloat(pos) * fallbackW
                        let box = OCRTextSelectionHelper.sanitizedCharBox(
                            rawBox,
                            fallbackX: fallbackX,
                            fallbackW: fallbackW,
                            lineBox: lineBox
                        )
                        charBoxes.append(OCRCharBox(character: ch, boundingBox: box))
                        idx = next
                        pos += 1
                    }
                    lines.append(OCRRecognizedLine(text: str, boundingBox: lineBox, charBoxes: charBoxes))
                }
                // Sort top-to-bottom (higher midY first), grouping visually same-line items left-to-right
                lines.sort { a, b in
                    let avgH = max(0.008, (a.boundingBox.height + b.boundingBox.height) * 0.5)
                    if abs(a.boundingBox.midY - b.boundingBox.midY) <= avgH * 0.55 {
                        return a.boundingBox.minX < b.boundingBox.minX
                    }
                    return a.boundingBox.midY > b.boundingBox.midY
                }
                DispatchQueue.main.async {
                    completion(.success(lines))
                }
            }

            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                if let cpuDevice = MLComputeDevice.allComputeDevices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(cpuDevice, for: .main)
                }
                do {
                    try handler.perform([request])
                } catch {
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }
}

/// Inline WeChat-style side panel displayed right beside the screenshot selection inside CaptureOverlayView.
final class OCRSidePanelView: NSView {
    var onClose: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "提取文字")
    private let statusLabel = NSTextField(labelWithString: "正在离线识别...")
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private var activeRequestID = UUID()
    private let weChatGreen = WeSnapTheme.green

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let contentW = max(120, scrollView.contentSize.width)
        if abs(textView.frame.width - contentW) > 0.5 {
            textView.frame.size.width = contentW
            textView.textContainer?.containerSize = NSSize(width: contentW, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    private func setupUI() {
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.985, alpha: 0.97).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.10).cgColor
        shadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowBlurRadius = 14
            s.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.24)
            return s
        }()

        // Header bar
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(frame: .zero)
        closeBtn.isBordered = false
        closeBtn.title = ""
        closeBtn.toolTip = "关闭文字面板"
        closeBtn.target = self
        closeBtn.action = #selector(closeTapped)
        if let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭") {
            closeBtn.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        }
        closeBtn.contentTintColor = NSColor(calibratedWhite: 0.45, alpha: 1.0)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(titleLabel)
        header.addSubview(closeBtn)

        let topDivider = NSView()
        topDivider.wantsLayer = true
        topDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        // Scrollable text view: always soft-wraps to fit panel width so NO text is clipped horizontally,
        // while preserving paragraph breaks, line breaks, and indentation from the source image.
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let initialW = max(200, frame.width)
        textView.frame = NSRect(x: 0, y: 0, width: initialW, height: max(120, frame.height - 82))
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textColor = NSColor(calibratedWhite: 0.12, alpha: 1.0)
        textView.insertionPointColor = weChatGreen
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        textView.defaultParagraphStyle = para
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1.0),
            .paragraphStyle: para
        ]
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.containerSize = NSSize(width: initialW, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView

        let bottomDivider = NSView()
        bottomDivider.wantsLayer = true
        bottomDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.08).cgColor
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false

        // Footer bar
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = WeSnapTheme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let mergeBtn = NSButton(title: "合并换行", target: self, action: #selector(copyMergedText))
        mergeBtn.bezelStyle = .rounded
        mergeBtn.controlSize = .small
        mergeBtn.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = NSButton(title: "复制全部", target: self, action: #selector(copyAllText))
        copyBtn.bezelStyle = .rounded
        copyBtn.controlSize = .small
        copyBtn.contentTintColor = weChatGreen
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        footer.addSubview(statusLabel)
        footer.addSubview(mergeBtn)
        footer.addSubview(copyBtn)

        addSubview(header)
        addSubview(topDivider)
        addSubview(scrollView)
        addSubview(bottomDivider)
        addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 24),
            closeBtn.heightAnchor.constraint(equalToConstant: 24),

            topDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footer.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 42),

            statusLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: mergeBtn.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            copyBtn.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            copyBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            mergeBtn.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -6),
            mergeBtn.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
    }

    /// Immediately displays precomputed Live-Text OCR lines without running a redundant Vision pass.
    func displayPrecomputedLines(_ lines: [OCRRecognizedLine]) {
        activeRequestID = UUID()
        let boxes = lines.map { OCRTextBox(text: $0.text, boundingBox: $0.boundingBox) }
        let formatted = OCREngine.formatLayoutPreserving(boxes)
        if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusLabel.stringValue = "未检测到文字"
            textView.string = ""
        } else {
            statusLabel.stringValue = "共 \(formatted.count) 字 · 保留原排版"
            textView.string = formatted
        }
    }

    func runOCR(on cgImage: CGImage) {
        let reqID = UUID()
        activeRequestID = reqID
        statusLabel.stringValue = "正在离线识别..."
        textView.string = ""
        OCREngine.shared.recognizeText(in: cgImage) { [weak self] result in
            guard let self = self, self.activeRequestID == reqID else { return }
            switch result {
            case .success(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.statusLabel.stringValue = "未检测到文字"
                    self.textView.string = ""
                } else {
                    self.statusLabel.stringValue = "共 \(text.count) 字 · 保留原排版"
                    self.textView.string = text
                }
            case .failure(let error):
                self.statusLabel.stringValue = "识别失败：\(error.localizedDescription)"
            }
        }
    }

    @objc private func copyAllText() {
        let text = textView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show("已复制全部文字（保留格式）")
    }

    @objc private func copyMergedText() {
        let text = textView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show("已合并换行并复制")
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

/// Standalone floating OCR panel (used by PinnedWindow and ScrollPreviewWindow).
final class OCRResultPanel: NSPanel {
    private static var activePanels: [OCRResultPanel] = []
    private let textView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "正在离线识别文字...")

    init(previewImage: CGImage, scaleFactor: CGFloat) {
        let panelWidth: CGFloat = 720
        let panelHeight: CGFloat = 480
        let visibleFrame = ScreenCaptureEngine.activeScreenVisibleFrame()
        let rect = NSRect(
            x: visibleFrame.midX - panelWidth / 2,
            y: visibleFrame.midY - panelHeight / 2,
            width: panelWidth,
            height: panelHeight
        )

        super.init(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )

        self.title = "提取文字（本地离线 OCR）"
        self.level = .floating
        self.isReleasedWhenClosed = false
        self.appearance = NSAppearance(named: .aqua)
        self.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        self.minSize = NSSize(width: 500, height: 340)

        setupUI(previewImage: previewImage, scaleFactor: scaleFactor)
        Self.activePanels.append(self)

        OCREngine.shared.recognizeText(in: previewImage) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.statusLabel.stringValue = "未检测到文字"
                    self.textView.string = ""
                } else {
                    self.statusLabel.stringValue = "识别完成 · 共 \(text.count) 字（保留原排版）"
                    self.textView.string = text
                }
            case .failure(let error):
                self.statusLabel.stringValue = "识别失败：\(error.localizedDescription)"
            }
        }
    }

    private func setupUI(previewImage: CGImage, scaleFactor: CGFloat) {
        let root = NSView(frame: contentLayoutRect)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0).cgColor
        contentView = root

        let split = NSSplitView(frame: .zero)
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false

        let leftContainer = NSView()
        leftContainer.wantsLayer = true
        leftContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.95, alpha: 1.0).cgColor

        let imageView = NSImageView()
        imageView.image = NSImage(
            cgImage: previewImage,
            size: NSSize(width: CGFloat(previewImage.width) / scaleFactor, height: CGFloat(previewImage.height) / scaleFactor)
        )
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        leftContainer.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leftContainer.leadingAnchor, constant: 12),
            imageView.trailingAnchor.constraint(equalTo: leftContainer.trailingAnchor, constant: -12),
            imageView.topAnchor.constraint(equalTo: leftContainer.topAnchor, constant: 12),
            imageView.bottomAnchor.constraint(equalTo: leftContainer.bottomAnchor, constant: -12)
        ])

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0)
        textView.textColor = NSColor(calibratedWhite: 0.14, alpha: 1.0)
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        para.lineBreakMode = .byWordWrapping
        textView.defaultParagraphStyle = para
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.containerSize = NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView

        split.addArrangedSubview(leftContainer)
        split.addArrangedSubview(scrollView)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        let bottomBar = NSView()
        bottomBar.wantsLayer = true
        bottomBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 1.0).cgColor
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = WeSnapTheme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = NSButton(title: "复制全部文字", target: self, action: #selector(copyAllText))
        copyBtn.bezelStyle = .rounded
        copyBtn.contentTintColor = WeSnapTheme.green
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        let copyNoNewlineBtn = NSButton(title: "合并换行并复制", target: self, action: #selector(copyMergedText))
        copyNoNewlineBtn.bezelStyle = .rounded
        copyNoNewlineBtn.translatesAutoresizingMaskIntoConstraints = false

        bottomBar.addSubview(statusLabel)
        bottomBar.addSubview(copyNoNewlineBtn)
        bottomBar.addSubview(copyBtn)

        root.addSubview(split)
        root.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: root.topAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 48),

            statusLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyNoNewlineBtn.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            copyBtn.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -14),
            copyBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            copyNoNewlineBtn.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -10),
            copyNoNewlineBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor)
        ])

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            split.setPosition(self.frame.width * 0.42, ofDividerAt: 0)
        }
    }

    @objc private func copyAllText() {
        let text = textView.string
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show("已复制识别文字")
    }

    @objc private func copyMergedText() {
        let text = textView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ToastHUD.show("已合并换行并复制")
    }

    override func close() {
        super.close()
        Self.activePanels.removeAll { $0 === self }
    }

    static func show(for cgImage: CGImage, scaleFactor: CGFloat) {
        let panel = OCRResultPanel(previewImage: cgImage, scaleFactor: scaleFactor)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}
