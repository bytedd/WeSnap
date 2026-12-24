import AVFoundation
import Cocoa
import CoreImage
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum RecordingFormat: String, Equatable {
    case gif
    case mp4

    var fileExtension: String { rawValue }
    var displayName: String { self == .gif ? "GIF" : "MP4" }
    var contentType: UTType { self == .gif ? .gif : .mpeg4Movie }
}

enum ExportCompressionPreset: Int, CaseIterable {
    case original = 0
    case balanced = 1
    case compact = 2

    var title: String {
        switch self {
        case .original: return "原画"
        case .balanced: return "均衡"
        case .compact: return "高压缩"
        }
    }

    var scaleMultiplier: CGFloat {
        switch self {
        case .original: return 1.0
        case .balanced: return 0.75
        case .compact: return 0.50
        }
    }

    var mp4BitrateMultiplier: Double {
        switch self {
        case .original: return 1.0
        case .balanced: return 0.55
        case .compact: return 0.28
        }
    }

    var mp4MaxDimension: CGFloat {
        switch self {
        case .original: return 4096
        case .balanced: return 1080
        case .compact: return 720
        }
    }

    var gifMaxDimension: CGFloat {
        switch self {
        case .original: return 1440
        case .balanced: return 960
        case .compact: return 640
        }
    }

    var gifFrameStride: Int {
        switch self {
        case .original: return 1
        case .balanced: return 1
        case .compact: return 2
        }
    }
}

struct RecordingMaskRegion {
    let rectNormalized: CGRect
    let isSolid: Bool
    let solidBGRA: (UInt8, UInt8, UInt8, UInt8)
    let blockSize: CGFloat

    init(
        rectNormalized: CGRect,
        isSolid: Bool = false,
        solidBGRA: (UInt8, UInt8, UInt8, UInt8) = (30, 28, 28, 255),
        blockSize: CGFloat = 16.0
    ) {
        self.rectNormalized = rectNormalized
        self.isSolid = isSolid
        self.solidBGRA = solidBGRA
        self.blockSize = blockSize
    }
}

struct RecordingOptions {
    let format: RecordingFormat
    let captureSystemAudio: Bool
    /// Normalized mask regions (0...1, AppKit bottom-left origin) inside the recording rect.
    let maskRegions: [RecordingMaskRegion]
    let watermarkConfig: WatermarkConfig
    let watermarkOverride: WatermarkSessionOverride?

    var mosaicRectsNormalized: [CGRect] { maskRegions.map { $0.rectNormalized } }

    init(
        format: RecordingFormat,
        captureSystemAudio: Bool,
        maskRegions: [RecordingMaskRegion],
        watermarkConfig: WatermarkConfig,
        watermarkOverride: WatermarkSessionOverride?
    ) {
        self.format = format
        self.captureSystemAudio = captureSystemAudio
        self.maskRegions = maskRegions
        self.watermarkConfig = watermarkConfig
        self.watermarkOverride = watermarkOverride
    }

    /// Backward-compatible convenience initializer.
    init(
        format: RecordingFormat,
        captureSystemAudio: Bool,
        mosaicRectsNormalized: [CGRect],
        solidRedaction: Bool,
        watermarkConfig: WatermarkConfig,
        watermarkOverride: WatermarkSessionOverride?
    ) {
        self.format = format
        self.captureSystemAudio = captureSystemAudio
        self.maskRegions = mosaicRectsNormalized.map {
            RecordingMaskRegion(rectNormalized: $0, isSolid: solidRedaction)
        }
        self.watermarkConfig = watermarkConfig
        self.watermarkOverride = watermarkOverride
    }

    var watermarkActiveForFormat: Bool {
        switch format {
        case .gif: return watermarkConfig.enabledForGIF
        case .mp4: return watermarkConfig.enabledForVideo
        }
    }
}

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

/// Pure-CPU in-place ROI frame processor applying anti-Depix mosaic / solid redaction and cached BGRA watermark
/// directly on locked BGRA buffers (<0.2 ms/frame, zero GPU/Metal dependency, 100% compatible across all Macs/VMs).
final class RecordingFrameProcessor {
    private let maskRegions: [RecordingMaskRegion]
    private let watermarkConfig: WatermarkConfig
    private let watermarkOverride: WatermarkSessionOverride?
    private let watermarkEnabled: Bool
    private let scaleFactor: CGFloat

    private var cachedWatermarkSize: CGSize = .zero
    private var cachedWatermarkBGRA: WatermarkRenderer.CachedBGRAOverlay?
    private var rngState: UInt64

    init(options: RecordingOptions, scaleFactor: CGFloat) {
        self.maskRegions = options.maskRegions.filter { !$0.isSolid } + options.maskRegions.filter { $0.isSolid }
        self.watermarkConfig = options.watermarkConfig
        self.watermarkOverride = options.watermarkOverride
        self.watermarkEnabled = options.watermarkActiveForFormat
        self.scaleFactor = max(1.0, scaleFactor)
        var sysRng = SystemRandomNumberGenerator()
        let seed = sysRng.next()
        self.rngState = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    var needsProcessing: Bool {
        !maskRegions.isEmpty || watermarkEnabled
    }

    /// Pre-renders the watermark overlay on the main thread before capture starts so `sampleQueue`
    /// never touches main-thread-only AppKit text/image drawing APIs.
    @MainActor
    func prepareWatermarkOverlay(pixelSize: CGSize) {
        guard watermarkEnabled, pixelSize.width > 0, pixelSize.height > 0 else { return }
        if cachedWatermarkSize != pixelSize {
            cachedWatermarkSize = pixelSize
            cachedWatermarkBGRA = WatermarkRenderer.makeOverlayBGRA(
                config: watermarkConfig,
                override: watermarkOverride,
                pixelSize: pixelSize,
                scaleFactor: scaleFactor
            )
        }
    }

    @inline(__always)
    private func nextRandomByte() -> UInt8 {
        rngState ^= rngState << 13
        rngState ^= rngState >> 7
        rngState ^= rngState << 17
        return UInt8(truncatingIfNeeded: rngState >> 32)
    }

    /// In-place pure-CPU ROI pixel mosaic / colored solid mask + cached ROI watermark alpha blend on a top-left BGRA buffer.
    func processInPlaceBGRA(
        _ base: UnsafeMutablePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard needsProcessing, width > 0, height > 0 else { return }

        // 1. Destructive Anti-Depix pixel mosaic or colored opaque solid mask (ROI-only, zero full-frame copy)
        if !maskRegions.isEmpty {
            var sysRng = SystemRandomNumberGenerator()
            rngState ^= sysRng.next() | 1

            for region in maskRegions {
                let norm = region.rectNormalized
                let x0 = max(0, min(width, Int((norm.minX * CGFloat(width)).rounded(.down))))
                let x1 = max(x0, min(width, Int((norm.maxX * CGFloat(width)).rounded(.up))))
                let y0 = max(0, min(height, Int(((1.0 - norm.maxY) * CGFloat(height)).rounded(.down))))
                let y1 = max(y0, min(height, Int(((1.0 - norm.minY) * CGFloat(height)).rounded(.up))))
                guard x1 > x0, y1 > y0 else { continue }

                if region.isSolid {
                    let (sb, sg, sr, sa) = region.solidBGRA
                    var pattern: UInt32 = UInt32(sb)
                        | (UInt32(sg) << 8)
                        | (UInt32(sr) << 16)
                        | (UInt32(sa) << 24)
                    let spanBytes = (x1 - x0) * 4
                    let xByteOffset = x0 * 4
                    for py in y0..<y1 {
                        memset_pattern4(base + py * bytesPerRow + xByteOffset, &pattern, spanBytes)
                    }
                } else {
                    let bs = max(12, Int((max(10.0, region.blockSize) * scaleFactor).rounded()))
                    var by = y0
                    while by < y1 {
                        let yEnd = min(by + bs, y1)
                        var bx = x0
                        while bx < x1 {
                            let xEnd = min(bx + bs, x1)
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
                                let jB = Int(nextRandomByte() % 45) - 22
                                let jG = Int(nextRandomByte() % 45) - 22
                                let jR = Int(nextRandomByte() % 45) - 22
                                let b = UInt8(clamping: (sumB / cnt) + jB)
                                let g = UInt8(clamping: (sumG / cnt) + jG)
                                let r = UInt8(clamping: (sumR / cnt) + jR)
                                for py in by..<yEnd {
                                    let row = base + py * bytesPerRow
                                    for px in bx..<xEnd {
                                        let off = px * 4
                                        row[off] = b
                                        row[off + 1] = g
                                        row[off + 2] = r
                                        row[off + 3] = 255
                                    }
                                }
                            }
                            bx += bs
                        }
                        by += bs
                    }
                }
            }
        }

        // 2. Cached pure-CPU premultiplied BGRA watermark blend (only touches tight watermark ROI)
        if watermarkEnabled {
            let sz = CGSize(width: width, height: height)
            if cachedWatermarkSize != sz {
                cachedWatermarkSize = sz
                if Thread.isMainThread {
                    cachedWatermarkBGRA = WatermarkRenderer.makeOverlayBGRA(
                        config: watermarkConfig,
                        override: watermarkOverride,
                        pixelSize: sz,
                        scaleFactor: scaleFactor
                    )
                } else {
                    let wmCfg = watermarkConfig
                    let wmOverride = watermarkOverride
                    let sf = scaleFactor
                    cachedWatermarkBGRA = DispatchQueue.main.sync {
                        WatermarkRenderer.makeOverlayBGRA(
                            config: wmCfg,
                            override: wmOverride,
                            pixelSize: sz,
                            scaleFactor: sf
                        )
                    }
                }
            }
            if let wm = cachedWatermarkBGRA, wm.roiWidth > 0, wm.roiHeight > 0 {
                let rx0 = max(0, wm.roiX0)
                let ry0 = max(0, wm.roiY0)
                let rx1 = min(width, wm.roiX1)
                let ry1 = min(height, wm.roiY1)
                let roiRowBytes = wm.roiWidth * 4
                wm.bytes.withUnsafeBufferPointer { wmBuf in
                    guard let wmPtr = wmBuf.baseAddress else { return }
                    for py in ry0..<ry1 {
                        let dstRow = base + py * bytesPerRow
                        let srcRow = wmPtr + (py - wm.roiY0) * roiRowBytes
                        for px in rx0..<rx1 {
                            let dOff = px * 4
                            let sOff = (px - wm.roiX0) * 4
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
        }
    }

    /// Copies a source CVPixelBuffer into a destination CVPixelBuffer and applies in-place CPU ROI processing.
    func copyAndProcess(from srcBuffer: CVPixelBuffer, to dstBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(srcBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dstBuffer, [])
            CVPixelBufferUnlockBaseAddress(srcBuffer, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(srcBuffer),
              let dstBase = CVPixelBufferGetBaseAddress(dstBuffer) else { return false }

        let w = min(CVPixelBufferGetWidth(srcBuffer), CVPixelBufferGetWidth(dstBuffer))
        let h = min(CVPixelBufferGetHeight(srcBuffer), CVPixelBufferGetHeight(dstBuffer))
        let srcBPR = CVPixelBufferGetBytesPerRow(srcBuffer)
        let dstBPR = CVPixelBufferGetBytesPerRow(dstBuffer)
        let rowBytes = w * 4

        if srcBPR == dstBPR {
            memcpy(dstBase, srcBase, srcBPR * h)
        } else {
            let sPtr = srcBase.assumingMemoryBound(to: UInt8.self)
            let dPtr = dstBase.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                memcpy(dPtr + y * dstBPR, sPtr + y * srcBPR, rowBytes)
            }
        }

        processInPlaceBGRA(
            dstBase.assumingMemoryBound(to: UInt8.self),
            width: w,
            height: h,
            bytesPerRow: dstBPR
        )
        return true
    }
}

/// Pure coordinate conversion from AppKit bottom-left selection into ScreenCaptureKit top-left sourceRect
/// and H.264-compatible even pixel dimensions.
struct RecordingCaptureGeometry: Equatable {
    let sourceRect: CGRect
    let pixelWidth: Int
    let pixelHeight: Int

    static func compute(
        displaySize: CGSize,
        screenFrameHeight: CGFloat,
        selectionRectLocal: CGRect,
        format: RecordingFormat,
        scaleFactor: CGFloat
    ) -> RecordingCaptureGeometry {
        let captureScale: CGFloat = (format == .gif) ? 1.0 : max(1.0, scaleFactor)
        let dispW = max(16, displaySize.width)
        let dispH = max(16, displaySize.height)
        let sel = selectionRectLocal.standardized
        let clampedX = max(0, min(dispW - 16, sel.minX))
        let rawTopY = screenFrameHeight - sel.maxY
        let clampedY = max(0, min(dispH - 16, rawTopY))
        let clampedW = max(16, min(dispW - clampedX, sel.width))
        let clampedH = max(16, min(dispH - clampedY, sel.height))
        let sourceRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)

        // H.264 requires even pixel dimensions >= 16.
        let rawW = max(16, Int((sourceRect.width * captureScale).rounded()))
        let rawH = max(16, Int((sourceRect.height * captureScale).rounded()))
        let evenW = max(16, rawW - (rawW % 2))
        let evenH = max(16, rawH - (rawH % 2))
        return RecordingCaptureGeometry(sourceRect: sourceRect, pixelWidth: evenW, pixelHeight: evenH)
    }
}

/// Pure VFR & monotonic PTS gating state machine for MP4 video/audio streams.
struct MP4TimestampGate {
    private(set) var sessionStartPTS: CMTime = .invalid
    private(set) var lastVideoPTS: CMTime = .invalid
    private(set) var lastAudioPTS: CMTime = .invalid
    private var lastAudioDuration: CMTime = .zero
    let heartbeatIntervalSeconds: Double

    init(heartbeatIntervalSeconds: Double = 1.0) {
        self.heartbeatIntervalSeconds = heartbeatIntervalSeconds
    }

    mutating func beginSession(at pts: CMTime) {
        sessionStartPTS = pts
    }

    func shouldAcceptVideo(pts: CMTime, isBitIdentical: () -> Bool) -> Bool {
        guard pts.isValid, pts.isNumeric else { return false }
        if lastVideoPTS.isValid {
            if CMTimeCompare(pts, lastVideoPTS) <= 0 {
                return false
            }
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, lastVideoPTS))
            if elapsed < heartbeatIntervalSeconds && isBitIdentical() {
                return false
            }
        }
        return true
    }

    mutating func recordAppendedVideo(pts: CMTime) {
        lastVideoPTS = pts
    }

    func shouldAcceptAudio(pts: CMTime) -> Bool {
        guard pts.isValid, pts.isNumeric else { return false }
        if sessionStartPTS.isValid && CMTimeCompare(pts, sessionStartPTS) < 0 {
            return false
        }
        if lastAudioPTS.isValid && CMTimeCompare(pts, lastAudioPTS) <= 0 {
            return false
        }
        return true
    }

    mutating func recordAppendedAudio(pts: CMTime, duration: CMTime = .zero) {
        lastAudioPTS = pts
        lastAudioDuration = duration.isNumeric && duration.seconds > 0 ? duration : .zero
    }

    var finalEndPTS: CMTime {
        guard lastVideoPTS.isValid else { return .invalid }
        let videoEnd = CMTimeAdd(lastVideoPTS, CMTime(value: 1, timescale: 30))
        if lastAudioPTS.isValid {
            return CMTimeMaximum(videoEnd, CMTimeAdd(lastAudioPTS, lastAudioDuration))
        }
        return videoEnd
    }

    func finalEndPTS(elapsedSeconds: Double) -> CMTime {
        let tail = finalEndPTS
        guard tail.isValid, sessionStartPTS.isValid, elapsedSeconds.isFinite, elapsedSeconds > 0 else { return tail }
        return CMTimeMaximum(tail, CMTimeAdd(sessionStartPTS, CMTime(seconds: elapsedSeconds, preferredTimescale: 600)))
    }
}

/// Manages a live ScreenCaptureKit regional recording session (GIF or MP4) with mouse-transparent border and mini control HUD.
final class ScreenRecordingController: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let gifMaxDurationSeconds = 60
    static let minimumRecordingFreeBytes: Int64 = 256 * 1024 * 1024

    static func shouldStopForDuration(format: RecordingFormat, elapsed: TimeInterval) -> Bool {
        format == .gif && elapsed >= Double(gifMaxDurationSeconds)
    }

    private static func hasRecordingDiskSpace() -> Bool {
        let path = FileManager.default.temporaryDirectory.path
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let free = attributes[.systemFreeSize] as? NSNumber else { return true }
        return free.int64Value >= minimumRecordingFreeBytes
    }

    @MainActor
    private static var activeController: ScreenRecordingController?

    private let displayID: CGDirectDisplayID
    private let screenFrame: CGRect
    private let selectionRectLocal: CGRect // AppKit bottom-left within screenFrame
    private let scaleFactor: CGFloat
    private let options: RecordingOptions

    private let sampleQueue = DispatchQueue(label: "com.wesnap.recording.sample", qos: .userInitiated)
    private let processor: RecordingFrameProcessor

    private var stream: SCStream?
    private var gifEncoder: GIFRecordingEncoder?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var tempMP4URL: URL?
    private var sessionStarted = false
    private var mp4WriterFailed = false
    private var timestampGate = MP4TimestampGate()
    private let stateLock = NSLock()
    private var _isStopping = false
    private var isStopping: Bool {
        get { stateLock.withLock { _isStopping } }
        set { stateLock.withLock { _isStopping = newValue } }
    }
    private var startTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var durationTimer: Timer?
    @MainActor private var nextDiskCheck: TimeInterval = 0
    @MainActor private var captureStarted = false

    // Exact full-frame VFR static-frame detection for MP4 (zero missed cursor/typing updates)
    private var prevVideoBGRA: [UInt8] = []
    private var prevVideoWidth: Int = 0
    private var prevVideoHeight: Int = 0

    private var borderWindow: NSPanel?
    private var hudWindow: NSPanel?
    private var timerLabel: NSTextField?

    @MainActor
    static var isRecording: Bool { activeController != nil }

    @MainActor
    static func stopIfActive() {
        activeController?.cancelRecording()
    }

    @MainActor
    static func finishIfActive() {
        activeController?.stopAndSaveClicked()
    }

    @MainActor
    static func start(
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        selectionRectLocal: CGRect,
        scaleFactor: CGFloat,
        options: RecordingOptions
    ) {
        guard activeController == nil else {
            ToastHUD.show("当前已有录制进行中")
            return
        }
        guard hasRecordingDiskSpace() else {
            ToastHUD.show("临时目录磁盘空间不足，无法开始录制。", duration: 2.5)
            return
        }
        let controller = ScreenRecordingController(
            displayID: displayID,
            screenFrame: screenFrame,
            selectionRectLocal: selectionRectLocal.standardized,
            scaleFactor: scaleFactor,
            options: options
        )
        activeController = controller
        controller.begin()
    }

    private init(
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        selectionRectLocal: CGRect,
        scaleFactor: CGFloat,
        options: RecordingOptions
    ) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.selectionRectLocal = selectionRectLocal
        self.scaleFactor = max(1.0, scaleFactor)
        self.options = options
        self.processor = RecordingFrameProcessor(options: options, scaleFactor: options.format == .gif ? 1.0 : scaleFactor)
        super.init()
    }

    // Swift 5-compatible transfer of a freshly fetched, read-only snapshot.
    // The fetching context neither retains nor accesses its content after return.
    // Only the main-actor startup task consumes the snapshot.
    private struct ShareableContentSnapshot: @unchecked Sendable {
        let content: SCShareableContent
    }

    private nonisolated static func fetchShareableContent() async throws -> ShareableContentSnapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return ShareableContentSnapshot(content: content)
    }

    // Invoke the callback-based APIs on the main actor so the non-Sendable
    // stream never crosses an actor boundary. Only the completion result is sent.
    @MainActor
    private static func startStream(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.startCapture(completionHandler: { @Sendable error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            })
        }
    }

    @MainActor
    private static func stopStream(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.stopCapture(completionHandler: { @Sendable error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            })
        }
    }

    @MainActor
    private func begin() {
        setupBorderAndHUD()

        Task {
            do {
                let snapshot = try await Self.fetchShareableContent()
                let content = snapshot.content
                if self.isStopping {
                    await self.finalizeCancelledStartup(streamToStop: nil)
                    return
                }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    throw ScreenCaptureError.displayNotFound
                }

                // Exclude our entire application so border, HUD, and any dynamic ToastHUD never pollute recordings
                let selfPID = ProcessInfo.processInfo.processIdentifier
                let ownApps = content.applications.filter { $0.processID == selfPID }
                let filter: SCContentFilter
                if !ownApps.isEmpty {
                    filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
                } else {
                    let excludedWindows = content.windows.filter { $0.owningApplication?.processID == selfPID }
                    filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
                }

                let cfg = SCStreamConfiguration()
                let isGIF = (options.format == .gif)

                let geometry = RecordingCaptureGeometry.compute(
                    displaySize: CGSize(width: CGFloat(display.width), height: CGFloat(display.height)),
                    screenFrameHeight: screenFrame.height,
                    selectionRectLocal: selectionRectLocal,
                    format: options.format,
                    scaleFactor: scaleFactor
                )
                cfg.sourceRect = geometry.sourceRect
                cfg.width = geometry.pixelWidth
                cfg.height = geometry.pixelHeight
                cfg.showsCursor = true
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                cfg.queueDepth = 5
                let fps: Int32 = isGIF ? 12 : 30
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: fps)
                cfg.capturesAudio = (!isGIF && options.captureSystemAudio)
                if cfg.capturesAudio {
                    cfg.sampleRate = 48_000
                    cfg.channelCount = 2
                }

                // Pre-render watermark overlay on @MainActor before capture starts so sampleQueue never invokes AppKit
                await MainActor.run {
                    self.processor.prepareWatermarkOverlay(pixelSize: CGSize(width: cfg.width, height: cfg.height))
                }
                if self.isStopping {
                    await self.finalizeCancelledStartup(streamToStop: nil)
                    return
                }

                if isGIF {
                    self.gifEncoder = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: Double(Self.gifMaxDurationSeconds + 1))
                } else {
                    try self.setupMP4Writer(width: cfg.width, height: cfg.height, includeAudio: cfg.capturesAudio)
                }

                let scStream = SCStream(filter: filter, configuration: cfg, delegate: self)
                try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
                if cfg.capturesAudio {
                    try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
                }
                if self.isStopping {
                    try? scStream.removeStreamOutput(self, type: .screen)
                    if cfg.capturesAudio { try? scStream.removeStreamOutput(self, type: .audio) }
                    await self.finalizeCancelledStartup(streamToStop: nil)
                    return
                }
                self.stream = scStream
                try await Self.startStream(scStream)

                if self.isStopping {
                    await self.finalizeCancelledStartup(streamToStop: scStream)
                    return
                }

                await MainActor.run {
                    guard !self.isStopping else { return }
                    self.captureStarted = true
                    self.startTime = ProcessInfo.processInfo.systemUptime
                    self.startTimer()
                }
            } catch {
                let failingStream = self.stream
                self.stream = nil
                if let s = failingStream {
                    try? s.removeStreamOutput(self, type: .screen)
                    try? s.removeStreamOutput(self, type: .audio)
                }
                self.sampleQueue.async { [weak self] in
                    self?.assetWriter?.cancelWriting()
                    self?.gifEncoder?.clear()
                    self?.cleanupTempFiles()
                }
                await MainActor.run {
                    if !self.isStopping {
                        ToastHUD.show("启动录制失败：\(error.localizedDescription)", duration: 2.8)
                    }
                    self.teardownWindows()
                    if Self.activeController === self {
                        Self.activeController = nil
                    }
                }
            }
        }
    }

    @MainActor
    private func finalizeCancelledStartup(streamToStop: SCStream?) async {
        if let s = streamToStop {
            try? await Self.stopStream(s)
            try? s.removeStreamOutput(self, type: .screen)
            try? s.removeStreamOutput(self, type: .audio)
        }
        self.stream = nil
        sampleQueue.async { [weak self] in
            self?.assetWriter?.cancelWriting()
            self?.gifEncoder?.clear()
            self?.cleanupTempFiles()
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.teardownWindows()
                if Self.activeController === self {
                    Self.activeController = nil
                }
            }
        }
    }

    private func setupMP4Writer(width: Int, height: Int, includeAudio: Bool) throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeSnap_rec_\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        self.tempMP4URL = tmp

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(2_000_000, width * height * 6),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        // Pure standard BGRA pixel buffer pool (no Metal-only compatibility flags)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: attrs
        )

        guard writer.canAdd(vInput) else {
            throw NSError(domain: "WeSnap.Recording", code: -10, userInfo: [NSLocalizedDescriptionKey: "无法添加视频写入轨道"])
        }
        writer.add(vInput)

        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: 128_000
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(aInput) else {
                throw NSError(domain: "WeSnap.Recording", code: -11, userInfo: [NSLocalizedDescriptionKey: "无法添加系统音频轨道"])
            }
            writer.add(aInput)
            self.audioInput = aInput
        }

        self.tempMP4URL = tmp
        self.assetWriter = writer
        self.videoInput = vInput
        self.pixelBufferAdaptor = adaptor
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isStopping, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        if type == .audio {
            guard !mp4WriterFailed, sessionStarted,
                  let writer = assetWriter, writer.status == .writing,
                  let aInput = audioInput, aInput.isReadyForMoreMediaData else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard timestampGate.shouldAcceptAudio(pts: pts) else { return }
            if aInput.append(sampleBuffer) {
                timestampGate.recordAppendedAudio(pts: pts, duration: CMSampleBufferGetDuration(sampleBuffer))
            } else if writer.status == .failed {
                mp4WriterFailed = true
            }
            return
        }

        // Ignore non-complete ScreenCaptureKit status frames (idle/blank/suspended)
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let rawStatus = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if options.format == .gif {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            gifEncoder?.append(pixelBuffer: pixelBuffer, pts: pts, processor: processor)
            return
        }

        // MP4 video path with strict status/PTS invariants and fail-closed redaction
        guard !mp4WriterFailed, let writer = assetWriter, let vInput = videoInput, let adaptor = pixelBufferAdaptor else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid, pts.isNumeric else { return }

        if !sessionStarted {
            guard writer.status == .unknown else {
                mp4WriterFailed = true
                return
            }
            guard writer.startWriting() else {
                mp4WriterFailed = true
                return
            }
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            timestampGate.beginSession(at: pts)
        }
        guard writer.status == .writing, vInput.isReadyForMoreMediaData else {
            if writer.status == .failed { mp4WriterFailed = true }
            return
        }
        guard timestampGate.shouldAcceptVideo(pts: pts, isBitIdentical: { self.isBitIdenticalToPreviousVideoFrame(pixelBuffer) }) else {
            return
        }

        if processor.needsProcessing {
            // Fail-closed privacy invariant: NEVER fall through and write an unmasked raw pixelBuffer.
            guard let pool = adaptor.pixelBufferPool else { return }
            var outBuf: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuf) == kCVReturnSuccess,
                  let dst = outBuf,
                  processor.copyAndProcess(from: pixelBuffer, to: dst) else {
                return
            }
            if adaptor.append(dst, withPresentationTime: pts) {
                snapshotVideoFrame(pixelBuffer)
                timestampGate.recordAppendedVideo(pts: pts)
            } else if writer.status == .failed {
                mp4WriterFailed = true
            }
            return
        }

        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            snapshotVideoFrame(pixelBuffer)
            timestampGate.recordAppendedVideo(pts: pts)
        } else if writer.status == .failed {
            mp4WriterFailed = true
        }
    }

    private func isBitIdenticalToPreviousVideoFrame(_ pb: CVPixelBuffer) -> Bool {
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        guard w == prevVideoWidth, h == prevVideoHeight, prevVideoBGRA.count == w * h * 4 else { return false }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return false }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let rowBytes = w * 4
        return prevVideoBGRA.withUnsafeBytes { prevBuf in
            guard let pPtr = prevBuf.baseAddress else { return false }
            if bpr == rowBytes {
                return memcmp(base, pPtr, rowBytes * h) == 0
            }
            for y in 0..<h {
                if memcmp(base + y * bpr, pPtr + y * rowBytes, rowBytes) != 0 {
                    return false
                }
            }
            return true
        }
    }

    private func snapshotVideoFrame(_ pb: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let rowBytes = w * 4
        let needed = rowBytes * h
        if prevVideoBGRA.count != needed {
            prevVideoBGRA = [UInt8](repeating: 0, count: needed)
        }
        prevVideoWidth = w
        prevVideoHeight = h
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        prevVideoBGRA.withUnsafeMutableBytes { dstBuf in
            guard let dPtr = dstBuf.baseAddress else { return }
            if bpr == rowBytes {
                memcpy(dPtr, base, needed)
            } else {
                for y in 0..<h {
                    memcpy(dPtr + y * rowBytes, base + y * bpr, rowBytes)
                }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.isStopping else { return }
            ToastHUD.show("录制已中断：\(error.localizedDescription)", duration: 2.5)
            self.stopAndSaveClicked()
        }
    }

    // MARK: - Border & Mini Control HUD

    @MainActor
    private func setupBorderAndHUD() {
        let globalSel = NSRect(
            x: screenFrame.origin.x + selectionRectLocal.origin.x,
            y: screenFrame.origin.y + selectionRectLocal.origin.y,
            width: selectionRectLocal.width,
            height: selectionRectLocal.height
        )

        // 1. Mouse-transparent recording border + subtle mosaic zone hints
        let pad: CGFloat = 4
        let borderFrame = globalSel.insetBy(dx: -pad, dy: -pad)
        let bWin = NSPanel(
            contentRect: borderFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bWin.level = .floating
        bWin.isOpaque = false
        bWin.backgroundColor = .clear
        bWin.hasShadow = false
        bWin.isReleasedWhenClosed = false
        bWin.ignoresMouseEvents = true
        bWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let borderView = RecordingBorderView(
            frame: NSRect(origin: .zero, size: borderFrame.size),
            inset: pad,
            mosaicRectsNormalized: options.mosaicRectsNormalized
        )
        bWin.contentView = borderView
        bWin.orderFrontRegardless()
        self.borderWindow = bWin

        // 2. Floating WeChat-light mini control bar outside the recording area
        let hudW: CGFloat = 290
        let hudH: CGFloat = 42
        let margin: CGFloat = 10
        var hudX = globalSel.midX - hudW / 2
        hudX = max(screenFrame.minX + 10, min(screenFrame.maxX - hudW - 10, hudX))
        var hudY = globalSel.minY - hudH - margin
        if hudY < screenFrame.minY + 10 {
            hudY = min(screenFrame.maxY - hudH - 10, globalSel.maxY + margin)
        }

        let hWin = NSPanel(
            contentRect: NSRect(x: hudX, y: hudY, width: hudW, height: hudH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hWin.appearance = WeSnapTheme.lightAppearance
        hWin.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        hWin.isOpaque = false
        hWin.backgroundColor = .clear
        hWin.hasShadow = true
        hWin.isReleasedWhenClosed = false
        hWin.isMovableByWindowBackground = true
        hWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let card = NSView(frame: NSRect(origin: .zero, size: NSSize(width: hudW, height: hudH)))
        WeSnapTheme.applyFloatingCardStyle(to: card, cornerRadius: 11, withShadow: false)

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = WeSnapTheme.cancelRed.cgColor
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false

        let badgeText = options.format == .gif
            ? "GIF · 最长60秒"
            : (options.captureSystemAudio ? "MP4 · 有声" : "MP4 · 静音")
        let badge = NSTextField(labelWithString: badgeText)
        badge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        badge.textColor = WeSnapTheme.textPrimary
        badge.translatesAutoresizingMaskIntoConstraints = false

        let tLbl = NSTextField(labelWithString: "00:00")
        tLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        tLbl.textColor = WeSnapTheme.textSecondary
        tLbl.translatesAutoresizingMaskIntoConstraints = false
        self.timerLabel = tLbl

        let stopBtn = NSButton(title: "停止", target: self, action: #selector(stopAndSaveClicked))
        stopBtn.bezelStyle = .rounded
        stopBtn.controlSize = .small
        stopBtn.contentTintColor = WeSnapTheme.green
        stopBtn.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.controlSize = .small
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        for v in [dot, badge, tLbl, stopBtn, cancelBtn] { card.addSubview(v) }
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            dot.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9),

            badge.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            badge.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            tLbl.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            tLbl.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            cancelBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            cancelBtn.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            stopBtn.trailingAnchor.constraint(equalTo: cancelBtn.leadingAnchor, constant: -6),
            stopBtn.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])

        hWin.contentView = card
        hWin.orderFrontRegardless()
        self.hudWindow = hWin
    }

    @MainActor
    private func startTimer() {
        durationTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsedSeconds = max(0, now - self.startTime)
                let elapsed = Int(elapsedSeconds)
                self.timerLabel?.stringValue = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
                if Self.shouldStopForDuration(format: self.options.format, elapsed: elapsedSeconds) {
                    ToastHUD.show("GIF 已录制 60 秒，自动停止并保存")
                    self.stopAndSaveClicked()
                } else if now >= self.nextDiskCheck {
                    self.nextDiskCheck = now + 1
                    if !Self.hasRecordingDiskSpace() {
                        ToastHUD.show("临时目录磁盘空间不足，自动停止录制", duration: 2.6)
                        self.stopAndSaveClicked()
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        durationTimer = timer
    }

    @MainActor
    @objc private func stopAndSaveClicked() {
        guard !isStopping else { return }
        guard captureStarted else {
            cancelRecording()
            return
        }
        isStopping = true
        durationTimer?.invalidate()
        durationTimer = nil
        teardownWindows()
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startTime)

        Task {
            if let s = stream {
                try? await Self.stopStream(s)
                try? s.removeStreamOutput(self, type: .screen)
                try? s.removeStreamOutput(self, type: .audio)
            }
            stream = nil

            // Always drain sampleQueue for BOTH GIF and MP4 so no in-flight frame callback races export/cleanup.
            sampleQueue.async { [weak self] in
                guard let self = self else { return }
                if self.options.format == .gif {
                    self.gifEncoder?.finishTiming(elapsedSeconds: min(Double(Self.gifMaxDurationSeconds), elapsed))
                    Task { @MainActor in
                        self.presentSavePanelForGIF()
                    }
                    return
                }

                if self.sessionStarted, let writer = self.assetWriter, writer.status == .writing {
                    self.videoInput?.markAsFinished()
                    self.audioInput?.markAsFinished()
                    let endPTS = self.timestampGate.finalEndPTS(elapsedSeconds: elapsed)
                    if endPTS.isValid {
                        writer.endSession(atSourceTime: endPTS)
                    }
                    writer.finishWriting {
                        let succeeded = (self.assetWriter?.status == .completed)
                        let errDesc = self.assetWriter?.error?.localizedDescription
                        Task { @MainActor in
                            if succeeded {
                                self.presentSavePanelForMP4()
                            } else {
                                ToastHUD.show("视频写入失败：\(errDesc ?? "未知错误")", duration: 2.6)
                                self.cleanupTempFiles()
                                if Self.activeController === self {
                                    Self.activeController = nil
                                }
                            }
                        }
                    }
                } else {
                    let errDesc = self.assetWriter?.error?.localizedDescription
                    self.assetWriter?.cancelWriting()
                    Task { @MainActor in
                        if let errDesc = errDesc {
                            ToastHUD.show("视频写入失败：\(errDesc)", duration: 2.6)
                        } else {
                            ToastHUD.show("未捕获到视频帧，已取消")
                        }
                        self.cleanupTempFiles()
                        if Self.activeController === self {
                            Self.activeController = nil
                        }
                    }
                }
            }
        }
    }

    @MainActor
    @objc private func cancelClicked() {
        cancelRecording()
    }

    @MainActor
    func cancelRecording() {
        guard !isStopping else { return }
        isStopping = true
        durationTimer?.invalidate()
        durationTimer = nil
        teardownWindows()

        Task {
            if let s = stream {
                try? await Self.stopStream(s)
                try? s.removeStreamOutput(self, type: .screen)
                try? s.removeStreamOutput(self, type: .audio)
            }
            stream = nil
            sampleQueue.async { [weak self] in
                guard let controller = self else { return }
                controller.assetWriter?.cancelWriting()
                controller.gifEncoder?.clear()
                controller.cleanupTempFiles()
                // Capture the immutable controller rather than the outer weak
                // storage when entering the concurrently executing MainActor task.
                Task { @MainActor in
                    if Self.activeController === controller {
                        Self.activeController = nil
                    }
                }
            }
        }
    }

    @MainActor
    private func presentSavePanelForGIF() {
        guard let encoder = gifEncoder, encoder.frameCount > 0 else {
            let reason = gifEncoder?.lastErrorMessage
            ToastHUD.show(reason.map { "GIF 录制失败：\($0)" } ?? "未捕获到 GIF 帧")
            gifEncoder?.clear()
            if Self.activeController === self { Self.activeController = nil }
            return
        }
        let (panel, seg) = makeSavePanelWithCompression(format: .gif)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let preset = ExportCompressionPreset(rawValue: seg.selectedSegment) ?? .original
            ToastHUD.show("正在导出 GIF（\(preset.title)）...", duration: 1.5)
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = encoder.writeGIF(to: url, preset: preset)
                let errMsg = encoder.lastErrorMessage
                Task { @MainActor in
                    if ok {
                        encoder.clear()
                        NSPasteboard.general.clearContents()
                        let copied = NSPasteboard.general.writeObjects([url as NSURL])
                        ToastHUD.show(copied ? "GIF 已保存并复制到剪贴板：\(url.lastPathComponent)" : "GIF 已保存，但复制到剪贴板失败", duration: 2.4)
                        if Self.activeController === self { Self.activeController = nil }
                    } else {
                        // Preserve recorded source so user can retry saving to another location
                        if self.askRetrySaveAfterFailure(title: "GIF 导出失败", detail: errMsg ?? "请检查目标磁盘空间或目录写入权限。") {
                            self.presentSavePanelForGIF()
                        } else {
                            encoder.clear()
                            if Self.activeController === self { Self.activeController = nil }
                        }
                    }
                }
            }
        } else {
            encoder.clear()
            if Self.activeController === self { Self.activeController = nil }
        }
    }

    @MainActor
    private func presentSavePanelForMP4() {
        guard let srcURL = tempMP4URL, FileManager.default.fileExists(atPath: srcURL.path) else {
            ToastHUD.show("视频写入失败")
            if Self.activeController === self { Self.activeController = nil }
            return
        }
        let (panel, seg) = makeSavePanelWithCompression(format: .mp4)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let dstURL = panel.url {
            let preset = ExportCompressionPreset(rawValue: seg.selectedSegment) ?? .original
            if preset != .original {
                ToastHUD.show("正在按「\(preset.title)」压缩导出 MP4...", duration: 1.8)
            }
            MP4ExportCompressor.export(sourceURL: srcURL, to: dstURL, preset: preset) { [weak self] ok, err in
                guard let self = self else { return }
                if ok {
                    self.cleanupTempFiles()
                    NSPasteboard.general.clearContents()
                    let copied = NSPasteboard.general.writeObjects([dstURL as NSURL])
                    ToastHUD.show(copied ? "视频已保存并复制到剪贴板：\(dstURL.lastPathComponent)" : "视频已保存，但复制到剪贴板失败", duration: 2.4)
                    if Self.activeController === self { Self.activeController = nil }
                } else {
                    if self.askRetrySaveAfterFailure(title: "视频导出失败", detail: err ?? "请检查目标磁盘空间或目录写入权限。") {
                        self.presentSavePanelForMP4()
                    } else {
                        self.cleanupTempFiles()
                        if Self.activeController === self { Self.activeController = nil }
                    }
                }
            }
        } else {
            cleanupTempFiles()
            if Self.activeController === self { Self.activeController = nil }
        }
    }

    @MainActor
    private func askRetrySaveAfterFailure(title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "\(detail)\n\n原始录制内容已保留，是否重新选择保存位置？"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "重新保存")
        alert.addButton(withTitle: "放弃")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    private func makeSavePanelWithCompression(format: RecordingFormat) -> (NSSavePanel, NSSegmentedControl) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "WeSnap_\(formatter.string(from: Date())).\(format.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.level = .floating

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 42))
        accessory.appearance = WeSnapTheme.lightAppearance

        let label = NSTextField(labelWithString: "压缩比例：")
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = WeSnapTheme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false

        let seg = NSSegmentedControl(
            labels: ExportCompressionPreset.allCases.map { $0.title },
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        seg.selectedSegment = ExportCompressionPreset.original.rawValue
        seg.controlSize = .regular
        seg.translatesAutoresizingMaskIntoConstraints = false

        accessory.addSubview(label)
        accessory.addSubview(seg)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            seg.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            seg.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            seg.trailingAnchor.constraint(lessThanOrEqualTo: accessory.trailingAnchor, constant: -12)
        ])

        panel.accessoryView = accessory
        return (panel, seg)
    }

    @MainActor
    private func teardownWindows() {
        borderWindow?.orderOut(nil)
        borderWindow?.close()
        borderWindow = nil
        hudWindow?.orderOut(nil)
        hudWindow?.close()
        hudWindow = nil
    }

    private func cleanupTempFiles() {
        if let url = tempMP4URL {
            try? FileManager.default.removeItem(at: url)
            tempMP4URL = nil
        }
    }
}

private final class RecordingBorderView: NSView {
    private let inset: CGFloat
    private let mosaicRectsNormalized: [CGRect]

    init(frame: NSRect, inset: CGFloat, mosaicRectsNormalized: [CGRect]) {
        self.inset = inset
        self.mosaicRectsNormalized = mosaicRectsNormalized
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let inner = bounds.insetBy(dx: inset, dy: inset)

        ctx.setStrokeColor(WeSnapTheme.green.cgColor)
        ctx.setLineWidth(2.0)
        ctx.stroke(inner.insetBy(dx: -1, dy: -1))

        // Subtle dashed hints showing active real-time mosaic zones (mouse-transparent so user can click through)
        if !mosaicRectsNormalized.isEmpty {
            ctx.setStrokeColor(WeSnapTheme.green.withAlphaComponent(0.75).cgColor)
            ctx.setFillColor(WeSnapTheme.green.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            for norm in mosaicRectsNormalized {
                let r = CGRect(
                    x: inner.minX + norm.minX * inner.width,
                    y: inner.minY + norm.minY * inner.height,
                    width: norm.width * inner.width,
                    height: norm.height * inner.height
                )
                ctx.fill(r)
                ctx.stroke(r)
            }
        }
    }
}
