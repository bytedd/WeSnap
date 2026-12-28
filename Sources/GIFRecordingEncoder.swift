import Cocoa
import CoreMedia
import CoreVideo

// MARK: - Pure-CPU Streaming Multi-Core GIF89a Dirty-Rect Encoder

/// Shared 255-color UI-optimized global palette (6x6x6 cube + 39 neutral grays, index 255 = transparent)
/// and precomputed 32 KB 5-5-5 RGB -> PaletteIndex LUT for O(1) quantization.
private enum FastGIFPalette {
    static let transparentIndex: UInt8 = 255

    static let rgbTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256 * 3)
        var idx = 0
        // 216-color 6x6x6 uniform cube
        for r in 0..<6 {
            let rv = UInt8((r * 255 + 2) / 5)
            for g in 0..<6 {
                let gv = UInt8((g * 255 + 2) / 5)
                for b in 0..<6 {
                    let bv = UInt8((b * 255 + 2) / 5)
                    table[idx * 3] = rv
                    table[idx * 3 + 1] = gv
                    table[idx * 3 + 2] = bv
                    idx += 1
                }
            }
        }
        // 39 smooth neutral gray shades (index 216..254) for crisp light/dark desktop UI & text
        for i in 0..<39 {
            let v = UInt8(((i + 1) * 255) / 40)
            table[(216 + i) * 3] = v
            table[(216 + i) * 3 + 1] = v
            table[(216 + i) * 3 + 2] = v
        }
        // Index 255 reserved for transparency
        table[255 * 3] = 0
        table[255 * 3 + 1] = 0
        table[255 * 3 + 2] = 0
        return table
    }()

    /// 32 KB LUT mapping 15-bit (r5 << 10 | g5 << 5 | b5) to nearest palette index 0...254.
    static let lut555: [UInt8] = {
        let pal = rgbTable
        var lut = [UInt8](repeating: 0, count: 32768)
        for r5 in 0..<32 {
            let r8 = (r5 << 3) | (r5 >> 2)
            for g5 in 0..<32 {
                let g8 = (g5 << 3) | (g5 >> 2)
                for b5 in 0..<32 {
                    let b8 = (b5 << 3) | (b5 >> 2)
                    var bestIdx = 0
                    var bestDist = Int.max
                    for p in 0..<255 {
                        let dr = r8 - Int(pal[p * 3])
                        let dg = g8 - Int(pal[p * 3 + 1])
                        let db = b8 - Int(pal[p * 3 + 2])
                        let d = dr * dr + dg * dg + db * db
                        if d < bestDist {
                            bestDist = d
                            bestIdx = p
                            if d == 0 { break }
                        }
                    }
                    lut[(r5 << 10) | (g5 << 5) | b5] = UInt8(bestIdx)
                }
            }
        }
        return lut
    }()
}

/// Fast pure-CPU GIF89a LZW encoder & decoder with flat open-addressing hash table.
private enum FastGIFLZW {
    static func encode(indices: UnsafePointer<UInt8>, count: Int, minCodeSize: Int = 8) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(max(64, count / 3))
        out.append(UInt8(minCodeSize))

        let clearCode = 1 << minCodeSize
        let eoiCode = clearCode + 1
        var nextCode = eoiCode + 1
        var codeSize = minCodeSize + 1
        var maxCode = (1 << codeSize) - 1

        let tableSize = 8192
        let tableMask = tableSize - 1
        var keys = [Int32](repeating: -1, count: tableSize)
        var vals = [Int16](repeating: 0, count: tableSize)

        var bitBuf: UInt32 = 0
        var bitCount = 0
        var subBlock = [UInt8](repeating: 0, count: 256)
        var subLen = 0

        @inline(__always) func flushSubBlock() {
            if subLen > 0 {
                out.append(UInt8(subLen))
                out.append(contentsOf: subBlock[0..<subLen])
                subLen = 0
            }
        }

        @inline(__always) func emit(_ code: Int) {
            bitBuf |= UInt32(code) << bitCount
            bitCount += codeSize
            while bitCount >= 8 {
                subBlock[subLen] = UInt8(bitBuf & 0xFF)
                subLen += 1
                if subLen == 255 { flushSubBlock() }
                bitBuf >>= 8
                bitCount -= 8
            }
        }

        emit(clearCode)
        if count > 0 {
            var prefix = Int(indices[0])
            for i in 1..<count {
                let suffix = Int(indices[i])
                let key = Int32((prefix << 8) | suffix)
                var slot = Int((UInt32(bitPattern: key) &* 2654435761) >> 19) & tableMask
                var found = -1
                while true {
                    let k = keys[slot]
                    if k == key {
                        found = Int(vals[slot])
                        break
                    } else if k == -1 {
                        break
                    }
                    slot = (slot + 1) & tableMask
                }
                if found != -1 {
                    prefix = found
                } else {
                    emit(prefix)
                    if nextCode < 4096 {
                        keys[slot] = key
                        vals[slot] = Int16(nextCode)
                        nextCode += 1
                        if nextCode > maxCode + 1 && codeSize < 12 {
                            codeSize += 1
                            maxCode = (1 << codeSize) - 1
                        }
                    } else {
                        emit(clearCode)
                        _ = keys.withUnsafeMutableBufferPointer { memset($0.baseAddress!, 0xFF, tableSize * 4) }
                        nextCode = eoiCode + 1
                        codeSize = minCodeSize + 1
                        maxCode = (1 << codeSize) - 1
                    }
                    prefix = suffix
                }
            }
            emit(prefix)
            // Keep eoiCode bit-width synchronized with standard GIF decoders when final code crosses a power-of-2 boundary.
            if nextCode == maxCode + 1 && codeSize < 12 {
                codeSize += 1
            }
        }
        emit(eoiCode)
        if bitCount > 0 {
            subBlock[subLen] = UInt8(bitBuf & 0xFF)
            subLen += 1
        }
        flushSubBlock()
        out.append(0)
        return out
    }

    static func decode(lzwBlock: UnsafePointer<UInt8>, byteCount: Int, expectedPixels: Int) -> [UInt8] {
        guard byteCount >= 2 else { return [UInt8](repeating: 0, count: expectedPixels) }
        let minCodeSize = Int(lzwBlock[0])
        let clearCode = 1 << minCodeSize
        let eoiCode = clearCode + 1

        var out = [UInt8]()
        out.reserveCapacity(expectedPixels)

        var prefix = [Int16](repeating: -1, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var stack = [UInt8](repeating: 0, count: 4096)
        for i in 0..<clearCode { suffix[i] = UInt8(i) }

        var codeSize = minCodeSize + 1
        var nextCode = eoiCode + 1
        var oldCode = -1
        var firstChar: UInt8 = 0

        var pos = 1
        var subRemaining = 0
        var bitBuf: UInt32 = 0
        var bitCount = 0

        @inline(__always) func nextCodeValue() -> Int? {
            while bitCount < codeSize {
                if subRemaining == 0 {
                    if pos >= byteCount { return nil }
                    subRemaining = Int(lzwBlock[pos])
                    pos += 1
                    if subRemaining == 0 { return nil }
                }
                if pos >= byteCount { return nil }
                bitBuf |= UInt32(lzwBlock[pos]) << bitCount
                pos += 1
                subRemaining -= 1
                bitCount += 8
            }
            let mask = UInt32((1 << codeSize) - 1)
            let code = Int(bitBuf & mask)
            bitBuf >>= codeSize
            bitCount -= codeSize
            return code
        }

        while out.count < expectedPixels, let code = nextCodeValue() {
            if code == clearCode {
                codeSize = minCodeSize + 1
                nextCode = eoiCode + 1
                oldCode = -1
                continue
            }
            if code == eoiCode { break }
            if oldCode == -1 {
                if code < clearCode {
                    let b = UInt8(code)
                    out.append(b)
                    firstChar = b
                    oldCode = code
                }
                continue
            }

            var inCode = code
            var sp = 0
            if code >= nextCode {
                stack[sp] = firstChar
                sp += 1
                inCode = oldCode
            }
            while inCode >= clearCode && sp < 4095 {
                stack[sp] = suffix[inCode]
                sp += 1
                inCode = Int(prefix[inCode])
            }
            if inCode >= 0 && inCode < clearCode {
                firstChar = suffix[inCode]
                stack[sp] = firstChar
                sp += 1
            }
            while sp > 0 && out.count < expectedPixels {
                sp -= 1
                out.append(stack[sp])
            }
            if nextCode < 4096 {
                prefix[nextCode] = Int16(oldCode)
                suffix[nextCode] = firstChar
                nextCode += 1
                if nextCode == (1 << codeSize) && codeSize < 12 {
                    codeSize += 1
                }
            }
            oldCode = code
        }
        if out.count < expectedPixels {
            out.append(contentsOf: repeatElement(0, count: expectedPixels - out.count))
        }
        return out
    }
}

/// Pure-CPU streaming GIF89a encoder with dirty-rect sub-frames, transparent delta pixels,
/// constant <25 MB RAM footprint during recording, instant original export, and multi-core
/// parallel downscale re-encoding for balanced/compact presets.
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
        let signature: UInt64
        let hasTransparency: Bool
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

    private var tempStreamURL: URL?
    private var fileHandle: FileHandle?
    private var currentFileOffset: UInt64 = 0
    private var trailerWritten: Bool = false
    private var streamFailed: Bool = false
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
                mergeDelayIntoLastFrame(addSeconds: max(0.02, min(60, delta)) - baseDelay)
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
        let sig: UInt64 = workBGRA.withUnsafeBufferPointer { ptr in
            FastFrameHash.bgraStrideHash64(ptr.baseAddress!, width: width, height: height, bytesPerRow: width * 4)
        }

        if frameMetas.isEmpty {
            canvasWidth = width
            canvasHeight = height
            openStreamFile(width: width, height: height)
            guard !streamFailed, fileHandle != nil else { return }
            prevBGRA = workBGRA
            prevIndices = [UInt8](repeating: 0, count: width * height)

            let lut = FastGIFPalette.lut555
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
            let lzw = prevIndices.withUnsafeBufferPointer { FastGIFLZW.encode(indices: $0.baseAddress!, count: width * height) }
            writeFrameBlock(
                left: 0, top: 0, width: width, height: height,
                lzw: lzw, delaySeconds: delaySeconds, signature: sig, hasTransparency: false
            )
            return
        }

        // Dimensions must match frame 0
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

        // Identical frame -> merge delay into previous frame (up to 650s GIF GCE limit)
        if maxY < minY {
            if let last = frameMetas.last, last.delaySeconds < 650.0 {
                mergeDelayIntoLastFrame(addSeconds: delaySeconds)
            }
            return
        }

        let dw = maxX - minX + 1
        let dh = maxY - minY + 1
        let lut = FastGIFPalette.lut555
        var subIndices = [UInt8](repeating: FastGIFPalette.transparentIndex, count: dw * dh)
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

        let lzw = subIndices.withUnsafeBufferPointer { FastGIFLZW.encode(indices: $0.baseAddress!, count: dw * dh) }
        writeFrameBlock(
            left: minX, top: minY, width: dw, height: dh,
            lzw: lzw, delaySeconds: delaySeconds, signature: sig, hasTransparency: true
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
        // GIF89a Header
        bytes.append(contentsOf: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]) // "GIF89a"
        bytes.append(UInt8(width & 0xFF))
        bytes.append(UInt8((width >> 8) & 0xFF))
        bytes.append(UInt8(height & 0xFF))
        bytes.append(UInt8((height >> 8) & 0xFF))
        bytes.append(0xF7) // Global Color Table (256 colors)
        bytes.append(0x00) // Background color index
        bytes.append(0x00) // Aspect ratio
        // Global Color Table (768 bytes)
        bytes.append(contentsOf: FastGIFPalette.rgbTable)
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
        // Graphic Control Extension (8 bytes)
        b.append(0x21)
        b.append(0xF9)
        b.append(0x04)
        // Disposal = 1 (Do Not Dispose = 0x04), Transparent flag = bit 0
        b.append(hasTransparency ? 0x05 : 0x04)
        b.append(UInt8(delayCS & 0xFF))       // offset +4
        b.append(UInt8((delayCS >> 8) & 0xFF)) // offset +5
        b.append(FastGIFPalette.transparentIndex)
        b.append(0x00)
        // Image Descriptor (10 bytes)
        b.append(0x2C)
        b.append(UInt8(left & 0xFF))
        b.append(UInt8((left >> 8) & 0xFF))
        b.append(UInt8(top & 0xFF))
        b.append(UInt8((top >> 8) & 0xFF))
        b.append(UInt8(width & 0xFF))
        b.append(UInt8((width >> 8) & 0xFF))
        b.append(UInt8(height & 0xFF))
        b.append(UInt8((height >> 8) & 0xFF))
        b.append(0x00) // No local color table, not interlaced
        return b
    }

    private func writeFrameBlock(
        left: Int, top: Int, width: Int, height: Int,
        lzw: [UInt8], delaySeconds: Double, signature: UInt64, hasTransparency: Bool
    ) {
        guard !streamFailed, let fh = fileHandle else { return }
        let effectiveDelay = delaySeconds.isFinite ? max(0.02, delaySeconds) : baseDelay
        let proposedExactDuration = exactDurationSeconds + effectiveDelay
        guard proposedExactDuration.isFinite else { return }
        // Quantize the cumulative timeline rather than each frame independently. This carries the
        // remainder into the next frame and keeps long recordings within +/-5 ms of real time.
        let targetCentiseconds = Int((proposedExactDuration * 100.0).rounded())
        let delayCS = UInt16(max(2, min(65535, targetCentiseconds - quantizedDurationCentiseconds)))
        do {
            if trailerWritten {
                // Rewind 1-byte trailer if another frame arrives after a previous export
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
                signature: signature,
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
        let updatedDelay = max(0.02, min(650, oldDelay + (addSeconds.isFinite ? addSeconds : 0)))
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

    /// Enforces the configured duration cap by shortening the last frame or dropping tail frames.
    /// The on-disk stream is truncated alongside metadata so the GIF trailer is written at the
    /// exact end of the retained data.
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
        // Truncate at the removed frame's GCE/header start, not at the end of its
        // LZW payload. Truncating at the payload end would leave an orphan frame in
        // the original GIF while only removing its metadata, bypassing the hard cap.
        let endOffset = last.frameStartFileOffset
        do {
            try fh.truncate(atOffset: endOffset)
            currentFileOffset = endOffset
            trailerWritten = false
            frameMetas.removeLast()
            return true
        } catch {
            markStreamFailure(error)
            return false
        }
    }

    private func finalizeStreamFileIfNeeded() -> Bool {
        if streamFailed {
            // A failed write only invalidates the partially written frame. Complete prefix frames
            // remain recoverable: reopen, discard the partial tail, then append a fresh trailer.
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
        // Callers that only exercise the frame-count limit may export without finishTiming();
        // enforce the wall-clock cap only after the recording timeline was explicitly finalized.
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
    /// - `.balanced` / `.compact`: downscale + dirty-rect LZW re-pack from compact stream
    func writeGIF(to url: URL, preset: ExportCompressionPreset) -> Bool {
        guard !frameMetas.isEmpty, let streamURL = tempStreamURL else { return false }
        guard finalizeStreamFileIfNeeded() else { return false }

        // Fast path: Original 100% (or when target size matches canvas and stride == 1)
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

        // Streaming Balanced / Compact export: O(1) frame memory (only 2 scaled canvases alive at once)
        // and correct delay attribution (skipped strided frames extend the previous emitted frame).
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

            try outFH.write(contentsOf: Self.makeGIFHeaderAndNetscape(width: targetW, height: targetH))

            var canvas = [UInt8](repeating: 0, count: srcW * srcH)
            var curScaled = [UInt8](repeating: 0, count: targetW * targetH)
            var prevScaled: [UInt8]? = nil
            var nextEmitCursor = 0

            for (idx, meta) in frameMetas.enumerated() {
                guard nextEmitCursor < emitIndices.count else { break }

                if meta.lzwByteLength > 0 {
                    try inFH.seek(toOffset: meta.lzwFileOffset)
                    if let lzwData = try inFH.read(upToCount: meta.lzwByteLength), lzwData.count == meta.lzwByteLength {
                        let decoded: [UInt8] = lzwData.withUnsafeBytes { rawBuf in
                            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                return [UInt8](repeating: 0, count: meta.width * meta.height)
                            }
                            return FastGIFLZW.decode(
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
                                        if !meta.hasTransparency || v != FastGIFPalette.transparentIndex {
                                            cp[dstRow + dx] = v
                                        }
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
                        let sp = sBuf.baseAddress!
                        let cp = cBuf.baseAddress!
                        for ty in 0..<targetH {
                            let sy = (ty * srcH) / targetH
                            let srcRow = sy * srcW
                            let dstRow = ty * targetW
                            for tx in 0..<targetW {
                                let sx = (tx * srcW) / targetW
                                sp[dstRow + tx] = cp[srcRow + sx]
                            }
                        }
                    }
                }

                if prevScaled == nil {
                    let lzw = curScaled.withUnsafeBufferPointer {
                        FastGIFLZW.encode(indices: $0.baseAddress!, count: targetW * targetH)
                    }
                    let hdr = Self.makeFrameHeader(
                        left: 0, top: 0, width: targetW, height: targetH,
                        delayCS: delayCS, hasTransparency: false
                    )
                    try outFH.write(contentsOf: hdr)
                    try outFH.write(contentsOf: lzw)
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
                        let single: [UInt8] = [FastGIFPalette.transparentIndex]
                        let lzw = single.withUnsafeBufferPointer { FastGIFLZW.encode(indices: $0.baseAddress!, count: 1) }
                        let hdr = Self.makeFrameHeader(left: 0, top: 0, width: 1, height: 1, delayCS: delayCS, hasTransparency: true)
                        try outFH.write(contentsOf: hdr)
                        try outFH.write(contentsOf: lzw)
                    } else {
                        let dw = maxX - minX + 1
                        let dh = maxY - minY + 1
                        var sub = [UInt8](repeating: FastGIFPalette.transparentIndex, count: dw * dh)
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
                        let lzw = sub.withUnsafeBufferPointer { FastGIFLZW.encode(indices: $0.baseAddress!, count: dw * dh) }
                        let hdr = Self.makeFrameHeader(
                            left: minX, top: minY, width: dw, height: dh,
                            delayCS: delayCS, hasTransparency: true
                        )
                        try outFH.write(contentsOf: hdr)
                        try outFH.write(contentsOf: lzw)
                    }
                }
            }

            try outFH.write(contentsOf: [0x3B]) // Trailer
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
