import AVFoundation
import Cocoa
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Image & Buffer Fixtures

func makeCanvas(width: Int, height: Int, fill: NSColor = .white, draw: ((CGContext) -> Void)? = nil) -> CGImage {
    let cs = WeSnapTheme.sRGBColorSpace
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    ctx.setFillColor(fill.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw?(ctx)
    return ctx.makeImage()!
}

func imagesDiffer(_ a: CGImage, _ b: CGImage) -> Bool {
    guard a.width == b.width, a.height == b.height else { return true }
    return readRGBABytes(from: a) != readRGBABytes(from: b)
}

func makeCVPixelBuffer(
    width: Int,
    height: Int,
    bytesPerRowAlignment: Int = 64,
    fillBGRA: (UInt8, UInt8, UInt8, UInt8) = (255, 255, 255, 255),
    draw: ((UnsafeMutablePointer<UInt8>, Int, Int, Int) -> Void)? = nil
) -> CVPixelBuffer? {
    let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferBytesPerRowAlignmentKey as String: bytesPerRowAlignment
    ]
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_32BGRA,
        attrs as CFDictionary,
        &pb
    )
    guard status == kCVReturnSuccess, let buffer = pb else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else {
        return nil
    }
    let bpr = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
        let row = base + y * bpr
        for x in 0..<width {
            let off = x * 4
            row[off] = fillBGRA.0
            row[off + 1] = fillBGRA.1
            row[off + 2] = fillBGRA.2
            row[off + 3] = fillBGRA.3
        }
    }
    draw?(base, width, height, bpr)
    return buffer
}

/// Deterministic high-entropy BGRA image that forces GIF LZW encoding past 4096 codes (dictionary clear/reset).
func makeHighEntropyBGRA(width: Int, height: Int, seed: UInt64 = 0x517CC1B727220A95) -> [UInt8] {
    var state = seed == 0 ? 1 : seed
    func nextU8() -> UInt8 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return UInt8(truncatingIfNeeded: state >> 24)
    }
    var buf = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let off = (y * width + x) * 4
            buf[off] = nextU8()
            buf[off + 1] = nextU8()
            buf[off + 2] = nextU8()
            buf[off + 3] = 255
        }
    }
    return buf
}

func makeCGImage(fromBGRA bgra: [UInt8], width: Int, height: Int) -> CGImage? {
    let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let provider = CGDataProvider(data: Data(bgra) as CFData) else { return nil }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: WeSnapTheme.sRGBColorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )
}

// MARK: - Temporary Directory Fixture

func withTempDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wesnap_test_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    return try body(dir)
}

// MARK: - OCR Fixture

func makeOCRLine(
    _ text: String,
    x: CGFloat,
    y: CGFloat,
    charWidth: CGFloat? = nil,
    totalWidth: CGFloat? = nil,
    height: CGFloat = 0.05
) -> OCRRecognizedLine {
    let count = max(1, text.count)
    let cw = charWidth ?? ((totalWidth ?? (0.04 * CGFloat(count))) / CGFloat(count))
    let width = totalWidth ?? (cw * CGFloat(count))
    var chars: [OCRCharBox] = []
    for (i, ch) in text.enumerated() {
        chars.append(OCRCharBox(
            character: ch,
            boundingBox: CGRect(x: x + CGFloat(i) * cw, y: y, width: cw, height: height)
        ))
    }
    return OCRRecognizedLine(
        text: text,
        boundingBox: CGRect(x: x, y: y, width: width, height: height),
        charBoxes: chars
    )
}

// MARK: - Synthetic MP4 Generator (Offline, Zero ScreenCaptureKit Dependency)

func makeSyntheticMP4(
    at url: URL,
    width: Int,
    height: Int,
    frameCount: Int = 4,
    fps: Int32 = 15
) throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let videoSettings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 1_500_000,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
        ]
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    input.expectsMediaDataInRealTime = false
    let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
    guard writer.canAdd(input) else {
        throw NSError(domain: "WeSnap.TestFixture", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot add video input"])
    }
    writer.add(input)
    guard writer.startWriting() else {
        throw writer.error ?? NSError(domain: "WeSnap.TestFixture", code: -2, userInfo: nil)
    }
    writer.startSession(atSourceTime: .zero)

    for i in 0..<frameCount {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.005)
        }
        guard let pb = makeCVPixelBuffer(
            width: width,
            height: height,
            fillBGRA: (UInt8((i * 50) % 255), UInt8((80 + i * 35) % 255), UInt8((220 - i * 40) % 255), 255)
        ) else {
            throw NSError(domain: "WeSnap.TestFixture", code: -3, userInfo: nil)
        }
        let pts = CMTime(value: CMTimeValue(i), timescale: fps)
        guard adaptor.append(pb, withPresentationTime: pts) else {
            throw writer.error ?? NSError(domain: "WeSnap.TestFixture", code: -4, userInfo: nil)
        }
    }
    input.markAsFinished()

    let sema = DispatchSemaphore(value: 0)
    writer.finishWriting { sema.signal() }
    sema.wait()
    if writer.status != .completed {
        throw writer.error ?? NSError(domain: "WeSnap.TestFixture", code: -5, userInfo: nil)
    }
}

// MARK: - Unified AppKit View Hierarchy Helpers

@MainActor
func findDescendants<T: NSView>(in root: NSView, ofType type: T.Type) -> [T] {
    var result: [T] = []
    if let match = root as? T {
        result.append(match)
    }
    for sub in root.subviews {
        result.append(contentsOf: findDescendants(in: sub, ofType: type))
    }
    return result
}

@MainActor
func findView(in root: NSView, identifier: String) -> NSView? {
    if root.accessibilityIdentifier() == identifier {
        return root
    }
    for sub in root.subviews {
        if let found = findView(in: sub, identifier: identifier) {
            return found
        }
    }
    return nil
}

/// AppKit Auto Layout positions native controls by their alignment rect, not the
/// frame that may include decorative padding or shadows. Keep full frame checks
/// for containers and custom views so genuinely clipped content still fails.
@MainActor
func layoutAuditRect(_ view: NSView) -> NSRect {
    if view is NSControl {
        return view.alignmentRect(forFrame: view.frame)
    }
    return view.frame
}

/// Collects all clipping or ambiguous Auto Layout violations in one pass and emits a single high-signal assertion.
@MainActor
func auditViewHierarchy(
    _ root: NSView,
    context: String,
    checkAmbiguity: Bool = true,
    file: String = #filePath,
    line: Int = #line
) {
    var violations: [String] = []

    @MainActor
    func visit(_ parent: NSView) {
        for sub in parent.subviews where !sub.isHidden {
            let f = layoutAuditRect(sub)
            let b = parent.bounds
            let tol: CGFloat = 0.75
            let inside = f.minX >= b.minX - tol && f.minY >= b.minY - tol && f.maxX <= b.maxX + tol && f.maxY <= b.maxY + tol
            if !inside {
                violations.append("Subview \(type(of: sub)) layout rect \(f) overflows superview \(type(of: parent)) bounds \(b)")
            }
            if checkAmbiguity && sub.hasAmbiguousLayout {
                violations.append("Subview \(type(of: sub)) has ambiguous Auto Layout")
            }
            let isLeafControl = (sub is NSControl) || (sub is NSScrollView)
            if !isLeafControl {
                visit(sub)
            }
        }
    }

    visit(root)
    expect(
        violations.isEmpty,
        "[\(context)] View hierarchy layout violations (\(violations.count)): \(violations.prefix(5).joined(separator: "; "))",
        file: file,
        line: line
    )
}

/// Collects all visible sibling overlap violations within `container` and emits a single assertion.
@MainActor
func assertNoSiblingOverlap(
    in container: NSView,
    context: String,
    file: String = #filePath,
    line: Int = #line
) {
    var overlaps: [String] = []
    let visible = container.subviews.filter { !$0.isHidden && $0.frame.width > 1 && $0.frame.height > 1 }
    for i in 0..<visible.count {
        for j in (i + 1)..<visible.count {
            let inter = visible[i].frame.intersection(visible[j].frame)
            if !inter.isNull && inter.width > 0.75 && inter.height > 0.75 {
                overlaps.append("\(type(of: visible[i])) \(visible[i].frame) overlaps \(type(of: visible[j])) \(visible[j].frame) by \(inter)")
            }
        }
    }
    expect(
        overlaps.isEmpty,
        "[\(context)] Sibling overlap violations (\(overlaps.count)): \(overlaps.prefix(5).joined(separator: "; "))",
        file: file,
        line: line
    )
}
