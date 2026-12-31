import Cocoa
import CoreMedia
import CoreVideo

/// Pure-CPU streaming GIF89a encoder with dirty-rect sub-frames, transparent delta pixels,
/// constant <25 MB RAM footprint during recording, instant original export, and area-averaged
/// buffered downscale re-encoding for balanced/compact presets.
final class GIFRecordingEncoder: @unchecked Sendable {
    private struct StreamFrameMeta {
        let left: Int
        let top: Int
        let width: Int
        let height: Int
        let frameStartFileOffset: UInt64
        let gceDelayFileOffset: UInt64
        let lzwFileOffset: UInt64
        let lzwByteLength: Int
        var delaySeconds: Double
        var delayCentiseconds: UInt16
        let hasTransparency: Bool
    }

    private enum ExportReadError: LocalizedError {
        case truncatedCache(expected: Int, actual: Int)

        var errorDescription: String? {
            switch self {
            case .truncatedCache(let expected, let actual):
                return "GIF 临时缓存数据损坏或被截断（期望 \(expected) 字节，实际 \(actual) 字节）。"
            }
        }
    }

    private let baseDelay: Double
    private let maxFrames: Int
    private let maxDurationSeconds: Double

    private var canvasWidth: Int = 0
    private var canvasHeight: Int = 0
    private var prevBGRA: [UInt8] = []
    private var workBGRA: [UInt8] = []
    private var prevIndices: [UInt8] = []
    private var frameMetas: [StreamFrameMeta] = []
    private let lzwScratch = GIFLZWEncoderScratch()

    private var tempStreamURL: URL?
    private var fileHandle: FileHandle?
    private var currentFileOffset: UInt64 = 0
    private var trailerWritten: Bool = false
    private var streamFailed: Bool = false
    private var needsKeyframe: Bool = false
    private(set) var lastErrorMessage: String?
    /// First write failure observed while streaming. Kept separately from export errors so the
    /// controller can warn that only the already-written prefix is recoverable.
    private(set) var streamFailureMessage: String?
    /// Total planned duration before GIF's 10 ms quantization and the actual written total.
    private var exactDurationSeconds: Double = 0
    private var quantizedDurationCentiseconds: Int = 0
    private var timingFinished: Bool = false
    private var lastFramePTS: CMTime = .invalid

    init(fps: Double = 12.0, maxDurationSeconds: Double = 60.0) {
        self.baseDelay = 1.0 / max(4.0, fps)
        self.maxFrames = Int((fps * maxDurationSeconds).rounded())
        self.maxDurationSeconds = max(0.02, maxDurationSeconds)
    }

    deinit {
        clear()
    }

    var frameCount: Int { frameMetas.count }
    var canRetryExport: Bool {
        frameMetas.count > 0 && tempStreamURL != nil && !streamFailed
    }

    /// Fast direct path from ScreenCaptureKit CVPixelBuffer (zero CGImage allocation).
    /// Accepts true presentation timestamp (`pts`) so event-driven static pauses preserve real wall-clock timing.
    func append(pixelBuffer: CVPixelBuffer, pts: CMTime = .invalid, processor: RecordingFrameProcessor?) {
        guard !streamFailed, frameMetas.count < maxFrames else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer), w >= 2, h >= 2 else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            return
        }

        guard frameMetas.isEmpty || (w == canvasWidth && h == canvasHeight) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
            return
        }
        if pts.isNumeric {
            if lastFramePTS.isValid {
                let delta = CMTimeGetSeconds(CMTimeSubtract(pts, lastFramePTS))
                guard delta.isFinite, delta > 0 else {
                    CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
                    return
                }
                // Replace the preceding frame's estimated base duration with its true hold time.
                let clampedDelta = min(60.0, delta)
                mergeDelayIntoLastFrame(addSeconds: clampedDelta - baseDelay)
            }
            lastFramePTS = pts
        }

        ensureWorkBuffer(width: w, height: h)
        let rowBytes = w * 4
        let srcPtr = base.assumingMemoryBound(to: UInt8.self)
        workBGRA.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstPtr = dstBuf.baseAddress else { return }
            if bpr == rowBytes {
                memcpy(dstPtr, srcPtr, rowBytes * h)
            } else {
                for y in 0..<h {
                    memcpy(dstPtr + y * rowBytes, srcPtr + y * bpr, rowBytes)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

        // Apply pure-CPU in-place ROI mosaic & cached watermark BEFORE exact 64-bit RGB diff
        if let proc = processor, proc.needsProcessing {
            workBGRA.withUnsafeMutableBufferPointer { dstBuf in
                if let ptr = dstBuf.baseAddress {
                    proc.processInPlaceBGRA(ptr, width: w, height: h, bytesPerRow: rowBytes)
                }
            }
        }

        appendProcessedWorkBGRA(width: w, height: h, delaySeconds: baseDelay)
    }

    /// Compatibility path for CGImage inputs (used by tests and standalone callers).
    func append(cgImage: CGImage) {
        guard !streamFailed, frameMetas.count < maxFrames else { return }
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 2, h >= 2 else { return }

        ensureWorkBuffer(width: w, height: h)
        let bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn: Bool = workBGRA.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: WeSnapTheme.sRGBColorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return }

        appendProcessedWorkBGRA(width: w, height: h, delaySeconds: baseDelay)
    }

    private func ensureWorkBuffer(width: Int, height: Int) {
        let needed = width * height * 4
        if workBGRA.count != needed {
            workBGRA = [UInt8](repeating: 0, count: needed)
        }
    }

    private func appendProcessedWorkBGRA(width: Int, height: Int, delaySeconds: Double) {
        if frameMetas.isEmpty || needsKeyframe {
            let isFirst = frameMetas.isEmpty
            if isFirst {
                canvasWidth = width
                canvasHeight = height
                openStreamFile(width: width, height: height)
                guard !streamFailed, fileHandle != nil else { return }
            } else {
                guard width == canvasWidth, height == canvasHeight else { return }
            }
            needsKeyframe = false
            prevBGRA = workBGRA
            if prevIndices.count != width * height {
                prevIndices = [UInt8](repeating: 0, count: width * height)
            }

            let lut = GIFPalette.lut555
            workBGRA.withUnsafeBufferPointer { srcBuf in
                prevIndices.withUnsafeMutableBufferPointer { dstBuf in
                    let sp = srcBuf.baseAddress!
                    let dp = dstBuf.baseAddress!
                    let total = width * height
                    for i in 0..<total {
                        let off = i * 4
                        let b5 = Int(sp[off] >> 3)
                        let g5 = Int(sp[off + 1] >> 3)
                        let r5 = Int(sp[off + 2] >> 3)
                        dp[i] = lut[(r5 << 10) | (g5 << 5) | b5]
                    }
                }
            }
            let lzw = prevIndices.withUnsafeBufferPointer {
                GIFLZWCodec.encode(indices: $0.baseAddress!, count: width * height, scratch: lzwScratch)
            }
            writeFrameBlock(
                left: 0, top: 0, width: width, height: height,
                lzw: lzw, delaySeconds: delaySeconds, hasTransparency: false
            )
            return
        }

        guard width == canvasWidth, height == canvasHeight else { return }

        // Alignment-safe, odd-width-exact 64-bit RGB diff scan to find minimal dirty bounding box.
        // Masks alpha byte (0x00FFFFFF per BGRA pixel) so alpha-only noise never triggers spurious full diffs.
        var minY = height, maxY = -1, minX = width, maxX = -1
        let rgbMask64: UInt64 = 0x00FF_FFFF_00FF_FFFF
        workBGRA.withUnsafeBytes { cBytes in
            prevBGRA.withUnsafeBytes { pBytes in
                let rowBytes = width * 4
                let u64PerRow = width / 2
                let hasOddPixel = (width & 1) != 0

                for y in 0..<height {
                    let rowByteOff = y * rowBytes
                    var rowChanged = false
                    for x2 in 0..<u64PerRow {
                        let byteOff = rowByteOff + x2 * 8
                        let cVal = cBytes.loadUnaligned(fromByteOffset: byteOff, as: UInt64.self) & rgbMask64
                        let pVal = pBytes.loadUnaligned(fromByteOffset: byteOff, as: UInt64.self) & rgbMask64
                        if cVal != pVal {
                            if !rowChanged {
                                rowChanged = true
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                            }
                            let px = x2 * 2
                            if px < minX { minX = px }
                            if px + 1 > maxX { maxX = px + 1 }
                        }
                    }
                    if hasOddPixel {
                        let off = rowByteOff + (width - 1) * 4
                        if cBytes[off] != pBytes[off] || cBytes[off + 1] != pBytes[off + 1] || cBytes[off + 2] != pBytes[off + 2] {
                            if !rowChanged {
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                            }
                            if width - 1 < minX { minX = width - 1 }
                            maxX = width - 1
                        }
                    }
                }
            }
        }

        if maxY < minY {
            if let last = frameMetas.last, last.delaySeconds < 650.0 {
                mergeDelayIntoLastFrame(addSeconds: delaySeconds)
            }
            return
        }

        let dw = maxX - minX + 1
        let dh = maxY - minY + 1
        let lut = GIFPalette.lut555
        var subIndices = [UInt8](repeating: GIFPalette.transparentIndex, count: dw * dh)
        var anyPaletteChange = false

        workBGRA.withUnsafeBufferPointer { cBuf in
            prevBGRA.withUnsafeMutableBufferPointer { pBuf in
                prevIndices.withUnsafeMutableBufferPointer { idxBuf in
                    let cp = cBuf.baseAddress!
                    let pp = pBuf.baseAddress!
                    let ip = idxBuf.baseAddress!
                    for dy in 0..<dh {
                        let sy = minY + dy
                        let rowBase = sy * width * 4
                        let idxRow = sy * width
                        let dstRow = dy * dw
                        for dx in 0..<dw {
                            let sx = minX + dx
                            let off = rowBase + sx * 4
                            if cp[off] != pp[off] || cp[off + 1] != pp[off + 1] || cp[off + 2] != pp[off + 2] {
                                pp[off] = cp[off]
                                pp[off + 1] = cp[off + 1]
                                pp[off + 2] = cp[off + 2]
                                pp[off + 3] = cp[off + 3]
                                let newIdx = lut[(Int(cp[off + 2] >> 3) << 10) | (Int(cp[off + 1] >> 3) << 5) | Int(cp[off] >> 3)]
                                if newIdx != ip[idxRow + sx] {
                                    ip[idxRow + sx] = newIdx
                                    subIndices[dstRow + dx] = newIdx
                                    anyPaletteChange = true
                                }
                            }
                        }
                    }
                }
            }
        }

        if !anyPaletteChange {
            if let last = frameMetas.last, last.delaySeconds < 650.0 {
                mergeDelayIntoLastFrame(addSeconds: delaySeconds)
            }
            return
        }

        let lzw = subIndices.withUnsafeBufferPointer {
            GIFLZWCodec.encode(indices: $0.baseAddress!, count: dw * dh, scratch: lzwScratch)
        }
        writeFrameBlock(
            left: minX, top: minY, width: dw, height: dh,
            lzw: lzw, delaySeconds: delaySeconds, hasTransparency: true
        )
    }

    private func markStreamFailure(_ error: Error) {
        streamFailed = true
        let message = error.localizedDescription
        lastErrorMessage = message
        if streamFailureMessage == nil { streamFailureMessage = message }
        try? fileHandle?.close()
        fileHandle = nil
    }

    private func openStreamFile(width: Int, height: Int) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeSnap_gif_stream_\(UUID().uuidString).gif")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            streamFailed = true
            lastErrorMessage = "无法创建 GIF 临时缓存文件"
            return
        }
        do {
            let fh = try FileHandle(forUpdating: url)
            let header = Self.makeGIFHeaderAndNetscape(width: width, height: height)
            try fh.write(contentsOf: header)
            tempStreamURL = url
            fileHandle = fh
            trailerWritten = false
            currentFileOffset = UInt64(header.count)
        } catch {
            try? FileManager.default.removeItem(at: url)
            markStreamFailure(error)
        }
    }

    private static func makeGIFHeaderAndNetscape(width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(13 + 768 + 19)
        bytes.append(contentsOf: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]) // "GIF89a"
        bytes.append(UInt8(width & 0xFF))
        bytes.append(UInt8((width >> 8) & 0xFF))
        bytes.append(UInt8(height & 0xFF))
        bytes.append(UInt8((height >> 8) & 0xFF))
        bytes.append(0xF7) // Global Color Table (256 colors)
        bytes.append(0x00) // Background color index
        bytes.append(0x00) // Aspect ratio
        bytes.append(contentsOf: GIFPalette.rgbTable)
        // NETSCAPE2.0 Infinite Loop Application Extension
        bytes.append(contentsOf: [
            0x21, 0xFF, 0x0B,
            0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
            0x03, 0x01, 0x00, 0x00, 0x00
        ])
        return bytes
    }

    private static func makeFrameHeader(
        left: Int, top: Int, width: Int, height: Int,
        delayCS: UInt16, hasTransparency: Bool
    ) -> [UInt8] {
        var b = [UInt8]()
        b.reserveCapacity(18)
        b.append(0x21)
        b.append(0xF9)
        b.append(0x04)
        b.append(hasTransparency ? 0x05 : 0x04)
        b.append(UInt8(delayCS & 0xFF))
        b.append(UInt8((delayCS >> 8) & 0xFF))
        b.append(GIFPalette.transparentIndex)
        b.append(0x00)
        b.append(0x2C)
        b.append(UInt8(left & 0xFF))
        b.append(UInt8((left >> 8) & 0xFF))
        b.append(UInt8(top & 0xFF))
        b.append(UInt8((top >> 8) & 0xFF))
        b.append(UInt8(width & 0xFF))
        b.append(UInt8((width >> 8) & 0xFF))
        b.append(UInt8(height & 0xFF))
        b.append(UInt8((height >> 8) & 0xFF))
        b.append(0x00)
        return b
    }

    private func writeFrameBlock(
        left: Int, top: Int, width: Int, height: Int,
        lzw: [UInt8], delaySeconds: Double, hasTransparency: Bool
    ) {
        guard !streamFailed, let fh = fileHandle else { return }
        let effectiveDelay = delaySeconds.isFinite ? max(0.02, delaySeconds) : baseDelay
        let proposedExactDuration = exactDurationSeconds + effectiveDelay
        guard proposedExactDuration.isFinite else { return }
        let targetCentiseconds = Int((proposedExactDuration * 100.0).rounded())
        let delayCS = UInt16(max(2, min(65535, targetCentiseconds - quantizedDurationCentiseconds)))
        do {
            if trailerWritten {
                currentFileOffset = max(0, currentFileOffset - 1)
                try fh.seek(toOffset: currentFileOffset)
                trailerWritten = false
            }
            let frameStartFileOffset = currentFileOffset
            let hdr = Self.makeFrameHeader(
                left: left, top: top, width: width, height: height,
                delayCS: delayCS, hasTransparency: hasTransparency
            )
            let gceDelayOffset = currentFileOffset + 4
            let lzwOffset = currentFileOffset + UInt64(hdr.count)
            try fh.seek(toOffset: currentFileOffset)
            try fh.write(contentsOf: hdr)
            try fh.write(contentsOf: lzw)
            currentFileOffset += UInt64(hdr.count + lzw.count)

            frameMetas.append(StreamFrameMeta(
                left: left, top: top, width: width, height: height,
                frameStartFileOffset: frameStartFileOffset,
                gceDelayFileOffset: gceDelayOffset,
                lzwFileOffset: lzwOffset,
                lzwByteLength: lzw.count,
                delaySeconds: effectiveDelay,
                delayCentiseconds: delayCS,
                hasTransparency: hasTransparency
            ))
            exactDurationSeconds = proposedExactDuration
            quantizedDurationCentiseconds += Int(delayCS)
        } catch {
            markStreamFailure(error)
        }
    }

    private func mergeDelayIntoLastFrame(addSeconds: Double) {
        guard !streamFailed, let lastIdx = frameMetas.indices.last, let fh = fileHandle else { return }
        let oldDelay = frameMetas[lastIdx].delaySeconds
        let oldCentiseconds = Int(frameMetas[lastIdx].delayCentiseconds)
        let updatedDelay = max(0.001, min(650, oldDelay + (addSeconds.isFinite ? addSeconds : 0)))
        let proposedExactDuration = max(0, exactDurationSeconds - oldDelay + updatedDelay)
        let previousQuantized = max(0, quantizedDurationCentiseconds - oldCentiseconds)
        let targetCentiseconds = Int((proposedExactDuration * 100.0).rounded())
        let delayCS = UInt16(max(2, min(65535, targetCentiseconds - previousQuantized)))
        let bytes: [UInt8] = [UInt8(delayCS & 0xFF), UInt8((delayCS >> 8) & 0xFF)]
        do {
            try fh.seek(toOffset: frameMetas[lastIdx].gceDelayFileOffset)
            try fh.write(contentsOf: bytes)
            try fh.seek(toOffset: currentFileOffset)
            frameMetas[lastIdx].delaySeconds = updatedDelay
            frameMetas[lastIdx].delayCentiseconds = delayCS
            exactDurationSeconds = proposedExactDuration
            quantizedDurationCentiseconds = previousQuantized + Int(delayCS)
        } catch {
            markStreamFailure(error)
        }
    }

    func finishTiming(elapsedSeconds: Double) {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0 else { return }
        timingFinished = true
        trimTimelineIfNeeded(to: maxDurationSeconds)
        let target = min(elapsedSeconds, maxDurationSeconds)
        if target > exactDurationSeconds + 0.0005 {
            mergeDelayIntoLastFrame(addSeconds: target - exactDurationSeconds)
        }
    }

    private func trimTimelineIfNeeded(to limit: Double) {
        guard exactDurationSeconds > limit + 0.0005, !streamFailed, fileHandle != nil else { return }
        while exactDurationSeconds > limit + 0.0005, let last = frameMetas.last {
            let excess = exactDurationSeconds - limit
            if frameMetas.count == 1 {
                let shortened = max(0.02, min(last.delaySeconds, limit))
                mergeDelayIntoLastFrame(addSeconds: shortened - last.delaySeconds)
                break
            }
            if last.delaySeconds - excess >= 0.02 {
                mergeDelayIntoLastFrame(addSeconds: -excess)
                break
            }
            guard removeLastFrameFromStream() else { break }
            exactDurationSeconds = max(0, exactDurationSeconds - last.delaySeconds)
            quantizedDurationCentiseconds = max(0, quantizedDurationCentiseconds - Int(last.delayCentiseconds))
        }
    }

    private func removeLastFrameFromStream() -> Bool {
        guard let last = frameMetas.last, let fh = fileHandle else { return false }
        let endOffset = last.frameStartFileOffset
        do {
            try fh.truncate(atOffset: endOffset)
            currentFileOffset = endOffset
            trailerWritten = false
            needsKeyframe = true
            frameMetas.removeLast()
            return true
        } catch {
            markStreamFailure(error)
            return false
        }
    }

    private func finalizeStreamFileIfNeeded() -> Bool {
        if streamFailed {
            guard !frameMetas.isEmpty, let url = tempStreamURL else { return false }
            do {
                let recoveredHandle = try FileHandle(forUpdating: url)
                try recoveredHandle.truncate(atOffset: currentFileOffset)
                fileHandle = recoveredHandle
                trailerWritten = false
                streamFailed = false
            } catch {
                lastErrorMessage = error.localizedDescription
                markStreamFailure(error)
                return false
            }
        }
        guard let fh = fileHandle else { return false }
        if timingFinished {
            trimTimelineIfNeeded(to: maxDurationSeconds)
        }
        guard !streamFailed else { return false }
        guard !trailerWritten else { return true }
        do {
            try fh.seek(toOffset: currentFileOffset)
            try fh.write(contentsOf: [0x3B]) // GIF Trailer
            currentFileOffset += 1
            trailerWritten = true
            try fh.synchronize()
            lastErrorMessage = nil
            return true
        } catch {
            markStreamFailure(error)
            return false
        }
    }

    /// Exports GIF using the selected compression preset:
    /// - `.original`: <5 ms atomic copy of the already-streamed GIF89a file (zero re-encoding)
    /// - `.balanced` / `.compact`: RGB area-averaged downscale + dirty-rect LZW re-pack with buffered I/O
    func writeGIF(to url: URL, preset: ExportCompressionPreset) -> Bool {
        guard !frameMetas.isEmpty, let streamURL = tempStreamURL else { return false }
        guard finalizeStreamFileIfNeeded() else { return false }

        let (targetW, targetH) = Self.targetDimensions(
            origW: canvasWidth, origH: canvasHeight,
            scale: preset.scaleMultiplier, maxDim: preset.gifMaxDimension
        )
        let stride = max(1, preset.gifFrameStride)
        if preset == .original || (stride == 1 && abs(targetW - canvasWidth) <= 2 && abs(targetH - canvasHeight) <= 2) {
            let stagingURL = url.deletingLastPathComponent()
                .appendingPathComponent(".WeSnap_gif_stage_\(UUID().uuidString).gif")
            do {
                try FileManager.default.copyItem(at: streamURL, to: stagingURL)
                try ImageExportHelper.installStagedFile(stagingURL, at: url)
                return true
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
                lastErrorMessage = error.localizedDescription
                return false
            }
        }

        let srcW = canvasWidth
        let srcH = canvasHeight

        var emitIndices: [Int] = []
        var emitDelaysCS: [Int] = []
        emitIndices.reserveCapacity((frameMetas.count + stride - 1) / stride)
        emitDelaysCS.reserveCapacity((frameMetas.count + stride - 1) / stride)
        for (idx, meta) in frameMetas.enumerated() {
            if (idx % stride == 0) || (idx == frameMetas.count - 1 && emitIndices.isEmpty) {
                emitIndices.append(idx)
                emitDelaysCS.append(Int(meta.delayCentiseconds))
            } else if !emitDelaysCS.isEmpty {
                emitDelaysCS[emitDelaysCS.count - 1] += Int(meta.delayCentiseconds)
            }
        }
        guard !emitIndices.isEmpty else { return false }

        let stagingURL = url.deletingLastPathComponent()
            .appendingPathComponent(".WeSnap_gif_stage_\(UUID().uuidString).gif")
        guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil) else {
            lastErrorMessage = "无法创建 GIF 导出临时文件"
            return false
        }

        do {
            let inFH = try FileHandle(forReadingFrom: streamURL)
            defer { try? inFH.close() }
            let outFH = try FileHandle(forWritingTo: stagingURL)
            var outClosed = false
            defer { if !outClosed { try? outFH.close() } }

            var outBuffer = [UInt8]()
            outBuffer.reserveCapacity(262_144)
            let flushOutBuffer = { () throws in
                if !outBuffer.isEmpty {
                    try outFH.write(contentsOf: outBuffer)
                    outBuffer.removeAll(keepingCapacity: true)
                }
            }
            let appendOut = { (bytes: [UInt8]) throws in
                outBuffer.append(contentsOf: bytes)
                if outBuffer.count >= 262_144 {
                    try flushOutBuffer()
                }
            }

            try appendOut(Self.makeGIFHeaderAndNetscape(width: targetW, height: targetH))

            var canvas = [UInt8](repeating: 0, count: srcW * srcH)
            var curScaled = [UInt8](repeating: 0, count: targetW * targetH)
            var prevScaled: [UInt8]? = nil
            var nextEmitCursor = 0
            let exportScratch = GIFLZWEncoderScratch()

            for (idx, meta) in frameMetas.enumerated() {
                guard nextEmitCursor < emitIndices.count else { break }

                if meta.lzwByteLength > 0 {
                    try inFH.seek(toOffset: meta.lzwFileOffset)
                    guard let lzwData = try inFH.read(upToCount: meta.lzwByteLength),
                          lzwData.count == meta.lzwByteLength else {
                        throw ExportReadError.truncatedCache(expected: meta.lzwByteLength, actual: 0)
                    }
                    let decoded: [UInt8] = lzwData.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return [UInt8](repeating: 0, count: meta.width * meta.height)
                        }
                        return GIFLZWCodec.decode(
                            lzwBlock: base,
                            byteCount: meta.lzwByteLength,
                            expectedPixels: meta.width * meta.height
                        )
                    }
                    canvas.withUnsafeMutableBufferPointer { cBuf in
                        decoded.withUnsafeBufferPointer { dBuf in
                            let cp = cBuf.baseAddress!
                            let dp = dBuf.baseAddress!
                            for dy in 0..<meta.height {
                                let dstRow = (meta.top + dy) * srcW + meta.left
                                let srcRow = dy * meta.width
                                for dx in 0..<meta.width {
                                    let v = dp[srcRow + dx]
                                    if !meta.hasTransparency || v != GIFPalette.transparentIndex {
                                        cp[dstRow + dx] = v
                                    }
                                }
                            }
                        }
                    }
                }

                guard idx == emitIndices[nextEmitCursor] else { continue }
                let combinedDelayCS = emitDelaysCS[nextEmitCursor]
                nextEmitCursor += 1
                let delayCS = UInt16(max(2, min(65535, combinedDelayCS)))

                curScaled.withUnsafeMutableBufferPointer { sBuf in
                    canvas.withUnsafeBufferPointer { cBuf in
                        GIFPalette.downscaleIndexedCanvas(
                            src: cBuf.baseAddress!,
                            srcW: srcW,
                            srcH: srcH,
                            dst: sBuf.baseAddress!,
                            dstW: targetW,
                            dstH: targetH
                        )
                    }
                }

                if prevScaled == nil {
                    let lzw = curScaled.withUnsafeBufferPointer {
                        GIFLZWCodec.encode(indices: $0.baseAddress!, count: targetW * targetH, scratch: exportScratch)
                    }
                    let hdr = Self.makeFrameHeader(
                        left: 0, top: 0, width: targetW, height: targetH,
                        delayCS: delayCS, hasTransparency: false
                    )
                    try appendOut(hdr)
                    try appendOut(lzw)
                    prevScaled = curScaled
                } else {
                    var minY = targetH, maxY = -1, minX = targetW, maxX = -1
                    curScaled.withUnsafeBufferPointer { cB in
                        prevScaled!.withUnsafeBufferPointer { pB in
                            let cp = cB.baseAddress!, pp = pB.baseAddress!
                            for y in 0..<targetH {
                                let row = y * targetW
                                for x in 0..<targetW {
                                    if cp[row + x] != pp[row + x] {
                                        if y < minY { minY = y }
                                        if y > maxY { maxY = y }
                                        if x < minX { minX = x }
                                        if x > maxX { maxX = x }
                                    }
                                }
                            }
                        }
                    }
                    if maxY < minY {
                        let single: [UInt8] = [GIFPalette.transparentIndex]
                        let lzw = single.withUnsafeBufferPointer {
                            GIFLZWCodec.encode(indices: $0.baseAddress!, count: 1, scratch: exportScratch)
                        }
                        let hdr = Self.makeFrameHeader(left: 0, top: 0, width: 1, height: 1, delayCS: delayCS, hasTransparency: true)
                        try appendOut(hdr)
                        try appendOut(lzw)
                    } else {
                        let dw = maxX - minX + 1
                        let dh = maxY - minY + 1
                        var sub = [UInt8](repeating: GIFPalette.transparentIndex, count: dw * dh)
                        curScaled.withUnsafeBufferPointer { cB in
                            prevScaled!.withUnsafeMutableBufferPointer { pB in
                                let cp = cB.baseAddress!, pp = pB.baseAddress!
                                for dy in 0..<dh {
                                    let row = (minY + dy) * targetW + minX
                                    let dstRow = dy * dw
                                    for dx in 0..<dw {
                                        let v = cp[row + dx]
                                        if v != pp[row + dx] {
                                            sub[dstRow + dx] = v
                                            pp[row + dx] = v
                                        }
                                    }
                                }
                            }
                        }
                        let lzw = sub.withUnsafeBufferPointer {
                            GIFLZWCodec.encode(indices: $0.baseAddress!, count: dw * dh, scratch: exportScratch)
                        }
                        let hdr = Self.makeFrameHeader(
                            left: minX, top: minY, width: dw, height: dh,
                            delayCS: delayCS, hasTransparency: true
                        )
                        try appendOut(hdr)
                        try appendOut(lzw)
                    }
                }
            }

            try appendOut([0x3B]) // Trailer
            try flushOutBuffer()
            try outFH.close()
            outClosed = true
            try ImageExportHelper.installStagedFile(stagingURL, at: url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func clear() {
        try? fileHandle?.close()
        fileHandle = nil
        if let url = tempStreamURL {
            try? FileManager.default.removeItem(at: url)
            tempStreamURL = nil
        }
        frameMetas.removeAll()
        prevBGRA.removeAll()
        workBGRA.removeAll()
        prevIndices.removeAll()
        canvasWidth = 0
        canvasHeight = 0
        currentFileOffset = 0
        trailerWritten = false
        streamFailed = false
        needsKeyframe = false
        lastErrorMessage = nil
        streamFailureMessage = nil
        exactDurationSeconds = 0
        quantizedDurationCentiseconds = 0
        timingFinished = false
        lastFramePTS = .invalid
    }

    private static func targetDimensions(origW: Int, origH: Int, scale: CGFloat, maxDim: CGFloat) -> (Int, Int) {
        var tw = CGFloat(origW) * scale
        var th = CGFloat(origH) * scale
        let longest = max(tw, th)
        if longest > maxDim && longest > 0 {
            let ratio = maxDim / longest
            tw *= ratio
            th *= ratio
        }
        return (max(2, Int(tw.rounded())), max(2, Int(th.rounded())))
    }
}
