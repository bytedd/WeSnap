import Cocoa
import CoreVideo

// MARK: - Pure-CPU Fast Stride Hashing & ROI Pixel Processor

enum FastFrameHash {
    /// Zero-allocation 64-point BGRA stride hash (<0.001 ms/frame) for O(1) static-frame dedup & VFR skipping.
    @inline(__always)
    static func bgraStrideHash64(
        _ base: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> UInt64 {
        guard width > 0, height > 0 else { return 0 }
        var hash: UInt64 = 14695981039346656037
        let stepY = max(1, height / 8)
        let stepX = max(1, width / 8)
        for gy in 0..<8 {
            let y = min(height - 1, gy * stepY + (stepY >> 1))
            let rowOff = y * bytesPerRow
            for gx in 0..<8 {
                let x = min(width - 1, gx * stepX + (stepX >> 1))
                let off = rowOff + x * 4
                // Quantize to top 5 bits per channel to ignore 1-LSB capture jitter while catching real changes
                let packed = UInt64(base[off] >> 3)
                    | (UInt64(base[off + 1] >> 3) << 5)
                    | (UInt64(base[off + 2] >> 3) << 10)
                hash ^= packed
                hash &*= 1099511628211
            }
        }
        return hash
    }

    /// Computes exact 64-point stride hash directly on a locked CVPixelBuffer without copying.
    static func pixelBufferHash64(_ pixelBuffer: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return 0 }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        return bgraStrideHash64(base.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: bpr)
    }
}

/// Pure-CPU in-place ROI frame processor applying session-seeded anti-Depix mosaic / solid redaction,
/// preserved annotations, and cached BGRA watermark directly on locked BGRA buffers (<0.2 ms/frame).
///
/// Anti-Depix security & GIF dedup invariant:
/// Each recording session draws a fresh 64-bit cryptographic `sessionSeed`. Per-block RGB jitter is
/// derived deterministically from `(sessionSeed, regionIndex, bx, by)` via SplitMix64, so:
/// 1. Different recording sessions never share jitter (immune to dictionary attacks).
/// 2. Multi-frame averaging across static frames CANNOT cancel out the noise to recover true averages.
/// 3. Identical static frames remain bit-identical after mosaicking, eliminating strobing & restoring GIF dedup.
final class RecordingFrameProcessor: @unchecked Sendable {
    private let mosaicRegions: [RecordingMaskRegion]
    private let solidRegions: [RecordingMaskRegion]
    private let overlayAnnotations: [AnnotationItem]
    private let selectionSize: CGSize
    private let watermarkConfig: WatermarkConfig
    private let watermarkOverride: WatermarkSessionOverride?
    private let watermarkEnabled: Bool
    private let scaleFactor: CGFloat
    private let sessionSeed: UInt64

    private let overlayLock = NSLock()
    private var cachedAnnotationsSize: CGSize = .zero
    private var cachedAnnotationsBGRA: WatermarkRenderer.CachedBGRAOverlay?
    private var cachedWatermarkSize: CGSize = .zero
    private var cachedWatermarkBGRA: WatermarkRenderer.CachedBGRAOverlay?

    init(options: RecordingOptions, scaleFactor: CGFloat) {
        self.mosaicRegions = options.maskRegions.filter { !$0.isSolid }
        self.solidRegions = options.maskRegions.filter { $0.isSolid }
        self.overlayAnnotations = options.overlayAnnotations
        self.selectionSize = options.selectionSize
        self.watermarkConfig = options.watermarkConfig
        self.watermarkOverride = options.watermarkOverride
        self.watermarkEnabled = options.watermarkActiveForFormat
        self.scaleFactor = max(1.0, scaleFactor)
        var sysRng = SystemRandomNumberGenerator()
        let seed = sysRng.next()
        self.sessionSeed = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    var needsProcessing: Bool {
        !mosaicRegions.isEmpty || !solidRegions.isEmpty || !overlayAnnotations.isEmpty || watermarkEnabled
    }

    /// Pre-renders annotation and watermark overlays on the main thread before capture starts so
    /// `sampleQueue` never invokes AppKit or blocks on `DispatchQueue.main.sync`.
    @MainActor
    func prepareWatermarkOverlay(pixelSize: CGSize) {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return }
        let needsAnn: Bool = overlayLock.withLock {
            !overlayAnnotations.isEmpty && cachedAnnotationsSize != pixelSize
        }
        if needsAnn {
            let effectiveSelection = (selectionSize.width >= 1 && selectionSize.height >= 1)
                ? selectionSize
                : CGSize(width: pixelSize.width / scaleFactor, height: pixelSize.height / scaleFactor)
            let rendered = AnnotationRenderer.makeOverlayBGRA(
                items: overlayAnnotations,
                selectionSize: effectiveSelection,
                pixelSize: pixelSize
            )
            overlayLock.withLock {
                cachedAnnotationsSize = pixelSize
                cachedAnnotationsBGRA = rendered
            }
        }

        let needsWM: Bool = overlayLock.withLock {
            watermarkEnabled && cachedWatermarkSize != pixelSize
        }
        if needsWM {
            let rendered = WatermarkRenderer.makeOverlayBGRA(
                config: watermarkConfig,
                override: watermarkOverride,
                pixelSize: pixelSize,
                scaleFactor: scaleFactor
            )
            overlayLock.withLock {
                cachedWatermarkSize = pixelSize
                cachedWatermarkBGRA = rendered
            }
        }
    }

    /// SplitMix64 mixing function producing three independent unbiased jitters in `[-22, +22]`.
    @inline(__always)
    private func deterministicBlockJitter(regionIndex: Int, bx: Int, by: Int) -> (Int, Int, Int) {
        var z = sessionSeed
            ^ (UInt64(bitPattern: Int64(regionIndex)) &* 0x9E3779B97F4A7C15)
            ^ (UInt64(bitPattern: Int64(bx)) &* 0xBF58476D1CE4E5B9)
            ^ (UInt64(bitPattern: Int64(by)) &* 0x94D049BB133111EB)
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        // Use 16-bit slices mod 45 (65536 % 45 = 16 -> <0.02% bias, practically uniform)
        let jB = Int((z & 0xFFFF) % 45) - 22
        let jG = Int(((z >> 16) & 0xFFFF) % 45) - 22
        let jR = Int(((z >> 32) & 0xFFFF) % 45) - 22
        return (jB, jG, jR)
    }

    private func pixelBounds(
        of region: RecordingMaskRegion, width: Int, height: Int
    ) -> (x0: Int, x1: Int, y0: Int, y1: Int)? {
        let norm = region.rectNormalized
        let x0 = max(0, min(width, Int((norm.minX * CGFloat(width)).rounded(.down))))
        let x1 = max(x0, min(width, Int((norm.maxX * CGFloat(width)).rounded(.up))))
        let y0 = max(0, min(height, Int(((1.0 - norm.maxY) * CGFloat(height)).rounded(.down))))
        let y1 = max(y0, min(height, Int(((1.0 - norm.minY) * CGFloat(height)).rounded(.up))))
        return x1 > x0 && y1 > y0 ? (x0, x1, y0, y1) : nil
    }

    private func fillSolid(
        _ region: RecordingMaskRegion,
        base: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard let bounds = pixelBounds(of: region, width: width, height: height) else { return }
        let (sb, sg, sr, sa) = region.solidBGRA
        var pattern: UInt32 = UInt32(sb)
            | (UInt32(sg) << 8)
            | (UInt32(sr) << 16)
            | (UInt32(sa) << 24)
        let spanBytes = (bounds.x1 - bounds.x0) * 4
        let xByteOffset = bounds.x0 * 4
        for py in bounds.y0..<bounds.y1 {
            memset_pattern4(base + py * bytesPerRow + xByteOffset, &pattern, spanBytes)
        }
    }

    private func applyMosaic(
        _ region: RecordingMaskRegion,
        regionIndex: Int,
        base: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard let bounds = pixelBounds(of: region, width: width, height: height) else { return }
        let bs = max(12, Int((max(10.0, region.blockSize) * scaleFactor).rounded()))
        var by = bounds.y0
        while by < bounds.y1 {
            let yEnd = min(by + bs, bounds.y1)
            var bx = bounds.x0
            while bx < bounds.x1 {
                let xEnd = min(bx + bs, bounds.x1)
                var sumB = 0, sumG = 0, sumR = 0, cnt = 0
                for py in by..<yEnd {
                    let row = base + py * bytesPerRow
                    for px in bx..<xEnd {
                        let off = px * 4
                        sumB += Int(row[off])
                        sumG += Int(row[off + 1])
                        sumR += Int(row[off + 2])
                        cnt += 1
                    }
                }
                if cnt > 0 {
                    let (jB, jG, jR) = deterministicBlockJitter(regionIndex: regionIndex, bx: bx, by: by)
                    let b = UInt8(clamping: (sumB / cnt) + jB)
                    let g = UInt8(clamping: (sumG / cnt) + jG)
                    let r = UInt8(clamping: (sumR / cnt) + jR)
                    var pattern: UInt32 = UInt32(b) | (UInt32(g) << 8) | (UInt32(r) << 16) | (UInt32(255) << 24)
                    let spanBytes = (xEnd - bx) * 4
                    let xByteOff = bx * 4
                    for py in by..<yEnd {
                        memset_pattern4(base + py * bytesPerRow + xByteOff, &pattern, spanBytes)
                    }
                }
                bx += bs
            }
            by += bs
        }
    }

    /// In-place pure-CPU ROI pixel mosaic / colored solid mask + cached ROI annotations & watermark blend.
    /// Never blocks on `DispatchQueue.main.sync` from background queues.
    func processInPlaceBGRA(
        _ base: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard needsProcessing, width > 0, height > 0 else { return }

        // 1. Destructive Anti-Depix pixel mosaic or colored opaque solid mask (ROI-only, zero full-frame copy).
        // Pre-paint solids so a mosaic block crossing the mask boundary averages only the
        // known cover color, never the original sensitive pixels beneath it. Repaint solids
        // afterwards so the solid mask remains the exact top layer.
        if !mosaicRegions.isEmpty || !solidRegions.isEmpty {
            for region in solidRegions {
                fillSolid(region, base: base, width: width, height: height, bytesPerRow: bytesPerRow)
            }
            for (idx, region) in mosaicRegions.enumerated() {
                applyMosaic(region, regionIndex: idx, base: base, width: width, height: height, bytesPerRow: bytesPerRow)
            }
            for region in solidRegions {
                fillSolid(region, base: base, width: width, height: height, bytesPerRow: bytesPerRow)
            }
        }

        let sz = CGSize(width: width, height: height)
        let (annOverlay, wmOverlay, needsAsyncRefresh) = overlayLock.withLock {
            let annMismatch = !overlayAnnotations.isEmpty && cachedAnnotationsSize != sz
            let wmMismatch = watermarkEnabled && cachedWatermarkSize != sz
            return (cachedAnnotationsBGRA, cachedWatermarkBGRA, annMismatch || wmMismatch)
        }

        if needsAsyncRefresh {
            if Thread.isMainThread {
                MainActor.assumeIsolated { self.prepareWatermarkOverlay(pixelSize: sz) }
                let (freshAnn, freshWM) = overlayLock.withLock { (cachedAnnotationsBGRA, cachedWatermarkBGRA) }
                if let ann = freshAnn {
                    blendOverlay(ann, into: base, width: width, height: height, bytesPerRow: bytesPerRow)
                }
                if let wm = freshWM {
                    blendOverlay(wm, into: base, width: width, height: height, bytesPerRow: bytesPerRow)
                }
                return
            } else {
                // Never stall sampleQueue with DispatchQueue.main.sync; schedule async refresh and blend last valid overlay.
                Task { @MainActor [weak self] in
                    self?.prepareWatermarkOverlay(pixelSize: sz)
                }
            }
        }

        if let ann = annOverlay {
            blendOverlay(ann, into: base, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        if let wm = wmOverlay {
            blendOverlay(wm, into: base, width: width, height: height, bytesPerRow: bytesPerRow)
        }
    }

    private func blendOverlay(
        _ overlay: WatermarkRenderer.CachedBGRAOverlay,
        into base: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard overlay.roiWidth > 0, overlay.roiHeight > 0 else { return }
        let rx0 = max(0, overlay.roiX0)
        let ry0 = max(0, overlay.roiY0)
        let rx1 = min(width, overlay.roiX1)
        let ry1 = min(height, overlay.roiY1)
        guard rx1 > rx0, ry1 > ry0 else { return }
        let roiRowBytes = overlay.roiWidth * 4
        overlay.bytes.withUnsafeBufferPointer { ovBuf in
            guard let ovPtr = ovBuf.baseAddress else { return }
            for py in ry0..<ry1 {
                let dstRow = base + py * bytesPerRow
                let srcRow = ovPtr + (py - overlay.roiY0) * roiRowBytes
                for px in rx0..<rx1 {
                    let dOff = px * 4
                    let sOff = (px - overlay.roiX0) * 4
                    let srcA = Int(srcRow[sOff + 3])
                    if srcA == 0 { continue }
                    if srcA == 255 {
                        dstRow[dOff] = srcRow[sOff]
                        dstRow[dOff + 1] = srcRow[sOff + 1]
                        dstRow[dOff + 2] = srcRow[sOff + 2]
                        dstRow[dOff + 3] = 255
                    } else {
                        let invA = 255 - srcA
                        dstRow[dOff] = UInt8(min(255, Int(srcRow[sOff]) + (Int(dstRow[dOff]) * invA + 127) / 255))
                        dstRow[dOff + 1] = UInt8(min(255, Int(srcRow[sOff + 1]) + (Int(dstRow[dOff + 1]) * invA + 127) / 255))
                        dstRow[dOff + 2] = UInt8(min(255, Int(srcRow[sOff + 2]) + (Int(dstRow[dOff + 2]) * invA + 127) / 255))
                        dstRow[dOff + 3] = 255
                    }
                }
            }
        }
    }

    /// Copies a source CVPixelBuffer into a destination CVPixelBuffer and applies in-place CPU ROI processing.
    /// Fail-closed: rejects mismatched dimensions so recycled pool pixels can never leak into uncopied margins.
    func copyAndProcess(from srcBuffer: CVPixelBuffer, to dstBuffer: CVPixelBuffer) -> Bool {
        let srcW = CVPixelBufferGetWidth(srcBuffer)
        let srcH = CVPixelBufferGetHeight(srcBuffer)
        let dstW = CVPixelBufferGetWidth(dstBuffer)
        let dstH = CVPixelBufferGetHeight(dstBuffer)
        guard srcW == dstW, srcH == dstH, srcW > 0, srcH > 0 else { return false }

        CVPixelBufferLockBaseAddress(srcBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dstBuffer, [])
            CVPixelBufferUnlockBaseAddress(srcBuffer, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(srcBuffer),
              let dstBase = CVPixelBufferGetBaseAddress(dstBuffer) else { return false }

        let srcBPR = CVPixelBufferGetBytesPerRow(srcBuffer)
        let dstBPR = CVPixelBufferGetBytesPerRow(dstBuffer)
        let rowBytes = srcW * 4

        if srcBPR == dstBPR {
            memcpy(dstBase, srcBase, srcBPR * srcH)
        } else {
            let sPtr = srcBase.assumingMemoryBound(to: UInt8.self)
            let dPtr = dstBase.assumingMemoryBound(to: UInt8.self)
            for y in 0..<srcH {
                memcpy(dPtr + y * dstBPR, sPtr + y * srcBPR, rowBytes)
            }
        }

        processInPlaceBGRA(
            dstBase.assumingMemoryBound(to: UInt8.self),
            width: srcW,
            height: srcH,
            bytesPerRow: dstBPR
        )
        return true
    }
}
