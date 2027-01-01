import Cocoa
import CoreMedia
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

/// Session-only snapshot of the two independent defaults. GIF never carries audio.
struct RecordingAudioSelection: Equatable {
    let system: Bool
    let microphone: Bool

    static let silent = RecordingAudioSelection(system: false, microphone: false)
    static let systemOnly = RecordingAudioSelection(system: true, microphone: false)
    static let microphoneOnly = RecordingAudioSelection(system: false, microphone: true)
    static let both = RecordingAudioSelection(system: true, microphone: true)
    static let all: [RecordingAudioSelection] = [.silent, .systemOnly, .microphoneOnly, .both]

    var summary: String {
        switch (system, microphone) {
        case (true, true): return "系统＋麦克风"
        case (true, false): return "系统声音"
        case (false, true): return "麦克风"
        case (false, false): return "静音"
        }
    }
}

struct RecordingOptions {
    let format: RecordingFormat
    let captureSystemAudio: Bool
    let captureMicrophone: Bool
    let microphoneDeviceID: String?

    var audioSelection: RecordingAudioSelection {
        RecordingAudioSelection(system: captureSystemAudio, microphone: captureMicrophone)
    }
    /// Normalized mask regions (0...1, AppKit bottom-left origin) inside the recording rect.
    let maskRegions: [RecordingMaskRegion]
    /// Selection-local non-mask annotations (rectangle, ellipse, arrow, brush, text, emoji) preserved from capture.
    let overlayAnnotations: [AnnotationItem]
    /// Logical selection size in AppKit points used to scale `overlayAnnotations` to pixel buffers.
    let selectionSize: CGSize
    let watermarkConfig: WatermarkConfig
    let watermarkOverride: WatermarkSessionOverride?

    var mosaicRectsNormalized: [CGRect] { maskRegions.map { $0.rectNormalized } }

    init(
        format: RecordingFormat,
        captureSystemAudio: Bool,
        captureMicrophone: Bool = false,
        microphoneDeviceID: String? = nil,
        maskRegions: [RecordingMaskRegion],
        overlayAnnotations: [AnnotationItem] = [],
        selectionSize: CGSize = .zero,
        watermarkConfig: WatermarkConfig,
        watermarkOverride: WatermarkSessionOverride?
    ) {
        self.format = format
        self.captureSystemAudio = format == .mp4 && captureSystemAudio
        self.captureMicrophone = format == .mp4 && captureMicrophone
        self.microphoneDeviceID = self.captureMicrophone ? microphoneDeviceID : nil
        self.maskRegions = maskRegions
        self.overlayAnnotations = overlayAnnotations
        self.selectionSize = selectionSize
        self.watermarkConfig = watermarkConfig
        self.watermarkOverride = watermarkOverride
    }

    /// Backward-compatible convenience initializer.
    init(
        format: RecordingFormat,
        captureSystemAudio: Bool,
        captureMicrophone: Bool = false,
        microphoneDeviceID: String? = nil,
        mosaicRectsNormalized: [CGRect],
        solidRedaction: Bool,
        watermarkConfig: WatermarkConfig,
        watermarkOverride: WatermarkSessionOverride?
    ) {
        self.format = format
        self.captureSystemAudio = format == .mp4 && captureSystemAudio
        self.captureMicrophone = format == .mp4 && captureMicrophone
        self.microphoneDeviceID = self.captureMicrophone ? microphoneDeviceID : nil
        self.maskRegions = mosaicRectsNormalized.map {
            RecordingMaskRegion(rectNormalized: $0, isSolid: solidRedaction)
        }
        self.overlayAnnotations = []
        self.selectionSize = .zero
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

enum RecordingStartError: LocalizedError, Equatable {
    case alreadyRecording
    case insufficientDiskSpace(availableBytes: Int64?)
    case invalidSelection
    case microphonePermissionDenied

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "已有录制正在进行，请先停止或保存当前录制。"
        case .insufficientDiskSpace(let availableBytes):
            let available = availableBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "未知"
            return "临时目录可用空间不足：至少需要 256 MB，当前可用 \(available)。请释放磁盘空间后重试。"
        case .invalidSelection:
            return "录制选区至少需要 16×16 点，请重新框选。"
        case .microphonePermissionDenied:
            return MicrophoneCapture.permissionMessage
        }
    }
}
