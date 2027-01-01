import AVFoundation
import Cocoa
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// Manages a live ScreenCaptureKit regional recording session (GIF or MP4) with mouse-transparent border and mini control HUD.
final class ScreenRecordingController: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let gifMaxDurationSeconds = 60
    static let minimumRecordingFreeBytes: Int64 = 256 * 1024 * 1024

    @MainActor
    private enum SessionState {
        case idle
        case starting
        case running
        case stopping
        case exporting
    }

    static func shouldStopForDuration(format: RecordingFormat, elapsed: TimeInterval) -> Bool {
        format == .gif && elapsed >= Double(gifMaxDurationSeconds)
    }

    private static func availableTemporaryBytes() -> Int64? {
        let tmpURL = FileManager.default.temporaryDirectory
        if let values = try? tmpURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let important = values.volumeAvailableCapacityForImportantUsage,
           important > 0 {
            return important
        }
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: tmpURL.path),
              let free = attributes[.systemFreeSize] as? NSNumber else { return nil }
        return free.int64Value
    }

    private static func hasRecordingDiskSpace() -> Bool {
        guard let available = availableTemporaryBytes() else { return true }
        return available >= minimumRecordingFreeBytes
    }

    /// Pure precondition check shared by production preflight and unit tests.
    static func preflightIssue(
        isRecording: Bool,
        availableBytes: Int64?,
        minimumBytes: Int64 = minimumRecordingFreeBytes
    ) -> RecordingStartError? {
        if isRecording { return .alreadyRecording }
        if let availableBytes, availableBytes < minimumBytes {
            return .insufficientDiskSpace(availableBytes: availableBytes)
        }
        return nil
    }

    /// Call before closing the capture overlay so failures never discard the user's selection.
    @MainActor
    static func preflight() -> RecordingStartError? {
        preflightIssue(
            isRecording: activeController != nil,
            availableBytes: availableTemporaryBytes(),
            minimumBytes: minimumRecordingFreeBytes
        )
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
    @MainActor private let presenter = RecordingOverlayPresenter()

    @MainActor private var sessionState: SessionState = .idle
    @MainActor private var interruptionReason: String?
    @MainActor private var diskCheckInFlight = false

    private var stream: SCStream?
    private var gifEncoder: GIFRecordingEncoder?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var microphone: MicrophoneCapture?
    // All mixer access is confined to sampleQueue, including stop-time flush.
    private var audioMixer: RecordingAudioMixer?
    private var tempMP4URL: URL?
    private var sessionStarted = false
    private var mp4WriterFailed = false
    private var timestampGate = MP4TimestampGate()
    private var firstVideoUptime: TimeInterval?

    private let stateLock = NSLock()
    private var _isStopping = false
    private var _fatalRecordingErrorMessage: String?
    private var _lastMicSampleUptime: TimeInterval?
    private var lastMicSampleUptime: TimeInterval? {
        get { stateLock.withLock { _lastMicSampleUptime } }
        set { stateLock.withLock { _lastMicSampleUptime = newValue } }
    }
    private var isStopping: Bool {
        get { stateLock.withLock { _isStopping } }
        set { stateLock.withLock { _isStopping = newValue } }
    }
    private var fatalRecordingErrorMessage: String? {
        get { stateLock.withLock { _fatalRecordingErrorMessage } }
        set { stateLock.withLock { _fatalRecordingErrorMessage = newValue } }
    }

    private var startTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var durationTimer: Timer?
    @MainActor private var nextDiskCheck: TimeInterval = 0

    // Exact full-frame VFR static-frame detection for MP4 with fast 64-point hash pre-reject
    private var prevVideoBGRA: [UInt8] = []
    private var prevVideoWidth: Int = 0
    private var prevVideoHeight: Int = 0
    private var prevVideoHash: UInt64 = 0
    private var hasPrevVideoHash = false

    @MainActor
    static var isRecording: Bool { activeController != nil }

    /// Stops an active recording or cleans up any temp files if termination happens during export/save.
    @MainActor
    static func stopIfActive() {
        guard let controller = activeController else { return }
        if controller.sessionState == .stopping || controller.sessionState == .exporting {
            controller.forceCleanupOnTerminate()
        } else {
            controller.cancelRecording()
        }
    }

    @MainActor
    static func finishIfActive() {
        activeController?.stopAndSaveClicked()
    }

    @MainActor
    @discardableResult
    static func start(
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        selectionRectLocal: CGRect,
        scaleFactor: CGFloat,
        options: RecordingOptions
    ) -> RecordingStartError? {
        if let issue = preflight() { return issue }
        let normalizedSelection = selectionRectLocal.standardized
        guard normalizedSelection.width >= 16, normalizedSelection.height >= 16 else {
            return .invalidSelection
        }
        let controller = ScreenRecordingController(
            displayID: displayID,
            screenFrame: screenFrame,
            selectionRectLocal: normalizedSelection,
            scaleFactor: scaleFactor,
            options: options
        )
        activeController = controller
        controller.begin()
        return nil
    }

    @MainActor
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

    private struct ShareableContentSnapshot: @unchecked Sendable {
        let content: SCShareableContent
    }

    private nonisolated static func fetchShareableContent() async throws -> ShareableContentSnapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return ShareableContentSnapshot(content: content)
    }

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
        sessionState = .starting
        presenter.show(
            screenFrame: screenFrame,
            selectionRectLocal: selectionRectLocal,
            options: options,
            target: self,
            stopAction: #selector(stopAndSaveClicked),
            cancelAction: #selector(cancelClicked)
        )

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

                // Exclude our entire application so border and recording HUD never pollute recordings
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

                // Pre-render annotations & watermark strictly on @MainActor before capture starts
                self.processor.prepareWatermarkOverlay(pixelSize: CGSize(width: cfg.width, height: cfg.height))
                if self.isStopping {
                    await self.finalizeCancelledStartup(streamToStop: nil)
                    return
                }

                if isGIF {
                    self.gifEncoder = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: Double(Self.gifMaxDurationSeconds))
                } else {
                    try self.setupMP4Writer(width: cfg.width, height: cfg.height, includeAudio: cfg.capturesAudio || options.captureMicrophone)
                }

                if options.captureMicrophone {
                    guard await MicrophoneCapture.requestPermission() else {
                        throw MicrophoneCapture.error(MicrophoneCapture.permissionMessage)
                    }
                    if self.isStopping {
                        await self.finalizeCancelledStartup(streamToStop: nil)
                        return
                    }
                    let mic = MicrophoneCapture(sampleQueue: self.sampleQueue, handleSample: { [weak self] buffer, pts in
                        self?.receiveMixedAudio(buffer, pts: pts, source: .microphone)
                    }, handleError: { [weak self] message in
                        Task { @MainActor [weak self] in self?.stopForMicrophoneFailure(message) }
                    })
                    self.microphone = mic
                    try await mic.start(deviceID: options.microphoneDeviceID)
                    if self.isStopping {
                        await self.finalizeCancelledStartup(streamToStop: nil)
                        return
                    }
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

                // Never expose `self.stream` until `startStream` settles so cancellation never races `startCapture`.
                try await Self.startStream(scStream)

                if self.isStopping {
                    await self.finalizeCancelledStartup(streamToStop: scStream)
                    return
                }

                self.stream = scStream
                self.sessionState = .running
                self.startTime = ProcessInfo.processInfo.systemUptime
                self.startTimer()
            } catch {
                let shouldReportFailure = !self.isStopping || self.fatalRecordingErrorMessage != nil
                self.isStopping = true
                self.sessionState = .stopping
                self.stream = nil
                await self.stopMicrophone()
                self.sampleQueue.async { [weak self] in
                    self?.assetWriter?.cancelWriting()
                    self?.gifEncoder?.clear()
                    self?.releaseVideoFrameBuffers()
                    Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        self.cleanupTempFiles()
                        self.presenter.teardown()
                        self.sessionState = .idle
                        if Self.activeController === self {
                            Self.activeController = nil
                        }
                        if shouldReportFailure {
                            RecordingSaveCoordinator.presentError(
                                title: "\(self.options.format.displayName) 录制启动失败",
                                message: "\(self.fatalRecordingErrorMessage ?? error.localizedDescription)\n\n本次未生成录制文件。"
                            )
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private func stopMicrophone() async {
        if let microphone { await microphone.stop() }
        microphone = nil
    }

    @MainActor
    private func stopForMicrophoneFailure(_ message: String) {
        guard !isStopping else { return }
        if sessionState == .running {
            interruptionReason = message
            stopAndSaveClicked()
        } else {
            fatalRecordingErrorMessage = message
            cancelRecording()
        }
    }

    @MainActor
    private func finalizeCancelledStartup(streamToStop: SCStream?) async {
        await stopMicrophone()
        if let s = streamToStop {
            try? await Self.stopStream(s)
            try? s.removeStreamOutput(self, type: .screen)
            try? s.removeStreamOutput(self, type: .audio)
        }
        self.stream = nil
        sampleQueue.async { [weak self] in
            self?.assetWriter?.cancelWriting()
            self?.gifEncoder?.clear()
            self?.releaseVideoFrameBuffers()
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.cleanupTempFiles()
                self.presenter.teardown()
                self.sessionState = .idle
                if Self.activeController === self {
                    Self.activeController = nil
                }
                if let message = self.fatalRecordingErrorMessage {
                    RecordingSaveCoordinator.presentError(title: "录制启动失败", message: message)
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
                throw NSError(domain: "WeSnap.Recording", code: -11, userInfo: [NSLocalizedDescriptionKey: "无法添加音频轨道"])
            }
            writer.add(aInput)
            self.audioInput = aInput
        }

        self.assetWriter = writer
        self.videoInput = vInput
        self.pixelBufferAdaptor = adaptor
    }

    // MARK: - SCStreamOutput

    private func failMP4Writer(_ writer: AVAssetWriter?, _ fallbackMessage: String) {
        guard !mp4WriterFailed else { return }
        mp4WriterFailed = true
        let message = writer?.error?.localizedDescription ?? fallbackMessage
        fatalRecordingErrorMessage = message
        Task { @MainActor [weak self] in self?.stopForRuntimeFailure() }
    }

    @MainActor
    private func stopForRuntimeFailure() {
        guard !isStopping else { return }
        if sessionState == .running {
            stopAndSaveClicked()
        } else {
            cancelRecording()
        }
    }

    /// Normalize the ScreenCaptureKit stream clock to the same host clock used
    /// by AVCaptureSession. The writer's video and mixed audio PTS then match.
    private func recordingPTS(_ buffer: CMSampleBuffer, stream: SCStream) -> CMTime {
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard options.captureMicrophone else { return pts }
        guard let clock = stream.synchronizationClock else { return .invalid }
        return CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
    }

    private func receiveMixedAudio(_ buffer: CMSampleBuffer, pts: CMTime, source: RecordingAudioSource) {
        guard !isStopping, !mp4WriterFailed, sessionStarted, CMSampleBufferDataIsReady(buffer),
              let writer = assetWriter, writer.status == .writing else { return }
        guard let index = audioMixer?.frameIndex(for: pts),
              let cursor = audioMixer?.nextFrame,
              let samples = RecordingAudioMixer.stereoSamples(from: buffer),
              audioMixer?.append(samples, source: source, startFrame: index) == true else {
            // Keep the recording already produced rather than discarding valid video
            // because a microphone format changed or an audio clock stalled.
            Task { @MainActor [weak self] in
                self?.stopForMicrophoneFailure("音频采集格式或时间戳异常，录制已自动停止。")
            }
            return
        }
        if source == .microphone, index + Int64(samples.count / 2) > cursor {
            lastMicSampleUptime = ProcessInfo.processInfo.systemUptime
        }
        flushMixedAudio(finishing: false)
    }

    private func flushMixedAudio(finishing: Bool, finalLimit: Int64? = nil) {
        guard let writer = assetWriter, writer.status == .writing, let input = audioInput,
              let mixerLimit = finishing ? audioMixer?.latestFrame : audioMixer?.readyThrough else { return }
        let limit = min(mixerLimit, finalLimit ?? mixerLimit)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while !mp4WriterFailed, let cursor = audioMixer?.nextFrame, cursor < limit {
            if !input.isReadyForMoreMediaData {
                guard finishing, ProcessInfo.processInfo.systemUptime < deadline, writer.status == .writing else { return }
                Thread.sleep(forTimeInterval: 0.005)
                continue
            }
            guard let block = audioMixer?.takeBlock(through: limit, finishing: finishing) else { return }
            guard timestampGate.shouldAcceptAudio(pts: block.pts),
                  let buffer = RecordingAudioMixer.makeSampleBuffer(samples: block.samples, pts: block.pts),
                  input.append(buffer) else {
                failMP4Writer(writer, "混合音频写入失败，本次录制无法继续")
                return
            }
            timestampGate.recordAppendedAudio(pts: block.pts, duration: CMTime(value: Int64(block.samples.count / 2), timescale: RecordingAudioMixer.sampleRate))
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isStopping, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        if options.format == .mp4, let writer = assetWriter, writer.status == .failed {
            failMP4Writer(writer, "MP4 写入器意外失败")
            return
        }

        if type == .audio {
            if options.captureMicrophone {
                receiveMixedAudio(sampleBuffer, pts: recordingPTS(sampleBuffer, stream: stream), source: .system)
                return
            }
            guard !mp4WriterFailed, sessionStarted,
                  let writer = assetWriter, writer.status == .writing,
                  let aInput = audioInput, aInput.isReadyForMoreMediaData else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard timestampGate.shouldAcceptAudio(pts: pts) else { return }
            if aInput.append(sampleBuffer) {
                timestampGate.recordAppendedAudio(pts: pts, duration: CMSampleBufferGetDuration(sampleBuffer))
            } else {
                failMP4Writer(writer, "系统音频写入失败，本次录制无法继续")
            }
            return
        }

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

        guard !mp4WriterFailed, let writer = assetWriter, let vInput = videoInput, let adaptor = pixelBufferAdaptor else { return }
        let pts = recordingPTS(sampleBuffer, stream: stream)
        guard pts.isValid, pts.isNumeric else {
            if options.captureMicrophone {
                Task { @MainActor [weak self] in self?.stopForMicrophoneFailure("无法同步屏幕与麦克风录制时间戳。") }
            }
            return
        }

        if !sessionStarted {
            guard writer.status == .unknown else {
                failMP4Writer(writer, "MP4 写入器未能进入可写入状态")
                return
            }
            guard writer.startWriting() else {
                failMP4Writer(writer, "无法启动 MP4 视频编码")
                return
            }
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            firstVideoUptime = ProcessInfo.processInfo.systemUptime
            timestampGate.beginSession(at: pts)
            if options.captureMicrophone {
                audioMixer = RecordingAudioMixer(origin: pts, includeSystem: options.captureSystemAudio)
            }
        }
        guard writer.status == .writing, vInput.isReadyForMoreMediaData else {
            if writer.status != .writing, writer.status != .unknown {
                failMP4Writer(writer, "MP4 写入器意外停止")
            }
            return
        }

        var frameWasBitIdentical = false
        let accepted = timestampGate.shouldAcceptVideo(pts: pts) {
            let identical = self.isBitIdenticalToPreviousVideoFrame(pixelBuffer)
            frameWasBitIdentical = identical
            return identical
        }
        guard accepted else { return }

        if processor.needsProcessing {
            guard let pool = adaptor.pixelBufferPool else { return }
            var outBuf: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuf) == kCVReturnSuccess,
                  let dst = outBuf,
                  processor.copyAndProcess(from: pixelBuffer, to: dst) else {
                return
            }
            if adaptor.append(dst, withPresentationTime: pts) {
                if !frameWasBitIdentical {
                    snapshotVideoFrame(pixelBuffer)
                }
                timestampGate.recordAppendedVideo(pts: pts)
            } else {
                failMP4Writer(writer, "视频帧写入失败，本次录制无法继续")
            }
            return
        }

        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            if !frameWasBitIdentical {
                snapshotVideoFrame(pixelBuffer)
            }
            timestampGate.recordAppendedVideo(pts: pts)
        } else {
            failMP4Writer(writer, "视频帧写入失败，本次录制无法继续")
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
        let currentHash = FastFrameHash.bgraStrideHash64(base.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: bpr)
        if hasPrevVideoHash && currentHash != prevVideoHash {
            return false
        }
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
        prevVideoHash = FastFrameHash.bgraStrideHash64(base.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: bpr)
        hasPrevVideoHash = true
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

    private func releaseVideoFrameBuffers() {
        prevVideoBGRA.removeAll(keepingCapacity: false)
        prevVideoWidth = 0
        prevVideoHeight = 0
        prevVideoHash = 0
        hasPrevVideoHash = false
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let description = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self = self, !self.isStopping else { return }
            if self.interruptionReason == nil {
                self.interruptionReason = "系统捕获流意外中断：\(description)"
            }
            self.stopAndSaveClicked()
        }
    }

    // MARK: - Timer & Lifecycle Controls

    @MainActor
    private func startTimer() {
        durationTimer?.invalidate()
        let isGIF = (options.format == .gif)
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self, !self.isStopping, self.sessionState == .running else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsedSeconds = max(0, now - self.startTime)
                self.presenter.updateTimer(
                    elapsedSeconds: elapsedSeconds,
                    isGIF: isGIF,
                    gifMaxSeconds: Self.gifMaxDurationSeconds
                )
                if self.options.captureMicrophone,
                   now - (self.lastMicSampleUptime ?? self.startTime) > 3 {
                    self.stopForMicrophoneFailure("超过 3 秒未收到麦克风数据，已停止录制并保留已录内容。")
                } else if Self.shouldStopForDuration(format: self.options.format, elapsed: elapsedSeconds) {
                    self.stopAndSaveClicked()
                } else if now >= self.nextDiskCheck, !self.diskCheckInFlight {
                    self.nextDiskCheck = now + 1.0
                    self.diskCheckInFlight = true
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        let hasSpace = Self.hasRecordingDiskSpace()
                        Task { @MainActor [weak self] in
                            guard let self = self else { return }
                            self.diskCheckInFlight = false
                            if !hasSpace, !self.isStopping, self.sessionState == .running {
                                self.interruptionReason = "临时目录剩余空间不足 256 MB，已自动停止录制并保留已录内容。"
                                self.stopAndSaveClicked()
                            }
                        }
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
        guard sessionState == .running else {
            cancelRecording()
            return
        }
        isStopping = true
        sessionState = .stopping
        durationTimer?.invalidate()
        durationTimer = nil
        presenter.teardown()
        let stopUptime = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, stopUptime - startTime)

        Task {
            await stopMicrophone()
            if let s = stream {
                try? await Self.stopStream(s)
                try? s.removeStreamOutput(self, type: .screen)
                try? s.removeStreamOutput(self, type: .audio)
            }
            stream = nil

            sampleQueue.async { [weak self] in
                guard let self = self else { return }
                self.releaseVideoFrameBuffers()

                if self.options.format == .gif {
                    self.gifEncoder?.finishTiming(elapsedSeconds: min(Double(Self.gifMaxDurationSeconds), elapsed))
                    Task { @MainActor in
                        self.sessionState = .exporting
                        self.presentSavePanelForGIF()
                    }
                    return
                }

                let videoElapsed = self.firstVideoUptime.map { max(0, stopUptime - $0) } ?? elapsed
                var truncatedAudioTail = false
                if self.options.captureMicrophone {
                    let limit = Int64((videoElapsed * Double(RecordingAudioMixer.sampleRate)).rounded())
                    self.flushMixedAudio(finishing: true, finalLimit: limit)
                    if let mixer = self.audioMixer {
                        truncatedAudioTail = mixer.nextFrame < min(mixer.latestFrame, limit)
                    }
                }
                let audioTailIssue = truncatedAudioTail
                self.audioMixer = nil
                let fatalMessage = self.fatalRecordingErrorMessage
                let hasAppendedVideo = self.timestampGate.lastVideoPTS.isValid
                if fatalMessage == nil, self.sessionStarted, hasAppendedVideo,
                   let writer = self.assetWriter, writer.status == .writing {
                    self.videoInput?.markAsFinished()
                    self.audioInput?.markAsFinished()
                    let endPTS = self.timestampGate.finalEndPTS(elapsedSeconds: videoElapsed)
                    if endPTS.isValid {
                        writer.endSession(atSourceTime: endPTS)
                    }
                    struct UncheckedWriterBox: @unchecked Sendable {
                        let writer: AVAssetWriter
                    }
                    let writerBox = UncheckedWriterBox(writer: writer)
                    writer.finishWriting {
                        let succeeded = (writerBox.writer.status == .completed)
                        let writerError = writerBox.writer.error?.localizedDescription
                        Task { @MainActor in
                            if succeeded {
                                if self.options.captureMicrophone, self.interruptionReason == nil {
                                    if self.lastMicSampleUptime == nil {
                                        self.interruptionReason = "本次没有收到麦克风数据，请检查所选输入设备与权限。"
                                    } else if audioTailIssue {
                                        self.interruptionReason = "音频编码器未能及时写完尾部音频，已保留可恢复的视频。"
                                    }
                                }
                                self.sessionState = .exporting
                                self.presentSavePanelForMP4()
                            } else {
                                self.cleanupTempFiles()
                                self.sessionState = .idle
                                if Self.activeController === self {
                                    Self.activeController = nil
                                }
                                RecordingSaveCoordinator.presentError(
                                    title: "MP4 录制保存失败",
                                    message: "\(writerError ?? "视频编码器未能完成文件写入。")\n\n本次录制内容无法恢复。"
                                )
                            }
                        }
                    }
                } else {
                    self.assetWriter?.cancelWriting()
                    let failureDetail = fatalMessage
                        ?? self.assetWriter?.error?.localizedDescription
                        ?? "未捕获到有效视频帧，或视频写入器未成功启动。"
                    Task { @MainActor in
                        self.cleanupTempFiles()
                        self.sessionState = .idle
                        if Self.activeController === self {
                            Self.activeController = nil
                        }
                        RecordingSaveCoordinator.presentError(
                            title: "MP4 录制中断",
                            message: "\(failureDetail)\n\n本次录制内容无法保存为视频。"
                        )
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
        let wasStarting = (sessionState == .starting)
        isStopping = true
        sessionState = .stopping
        durationTimer?.invalidate()
        durationTimer = nil
        presenter.teardown()

        // If startup is still awaiting SCStream.startCapture, let begin()'s continuation own teardown
        // so we never call stopCapture concurrently with startCapture or release activeController early.
        if wasStarting {
            return
        }

        let fatalMessage = fatalRecordingErrorMessage
        Task {
            await stopMicrophone()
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
                controller.releaseVideoFrameBuffers()
                controller.audioMixer = nil
                Task { @MainActor in
                    controller.cleanupTempFiles()
                    controller.sessionState = .idle
                    if Self.activeController === controller {
                        Self.activeController = nil
                    }
                    if let fatalMessage {
                        RecordingSaveCoordinator.presentError(
                            title: "\(controller.options.format.displayName) 录制中断",
                            message: "\(fatalMessage)\n\n本次录制内容无法保存。"
                        )
                    }
                }
            }
        }
    }

    /// Synchronous best-effort cleanup when macOS force-terminates during save panel or export.
    @MainActor
    private func forceCleanupOnTerminate() {
        isStopping = true
        durationTimer?.invalidate()
        durationTimer = nil
        presenter.teardown()
        if let microphone { Task { await microphone.stop() } }
        microphone = nil
        gifEncoder?.clear()
        cleanupTempFiles()
        sessionState = .idle
        if Self.activeController === self {
            Self.activeController = nil
        }
    }

    @MainActor
    private func presentSavePanelForGIF() {
        guard let encoder = gifEncoder, encoder.frameCount > 0 else {
            let detail = interruptionReason ?? gifEncoder?.lastErrorMessage ?? "未捕获到有效 GIF 帧，或临时录制文件无法写入。"
            gifEncoder?.clear()
            sessionState = .idle
            if Self.activeController === self { Self.activeController = nil }
            RecordingSaveCoordinator.presentError(
                title: "GIF 录制中断",
                message: "\(detail)\n\n没有可保存的录制内容。"
            )
            return
        }
        if let reason = interruptionReason {
            interruptionReason = nil
            RecordingSaveCoordinator.presentInterruptionNotice(title: "GIF 录制已自动停止", message: reason)
        }
        if let writeFailure = encoder.streamFailureMessage {
            guard RecordingSaveCoordinator.askKeepPartialGIF(writeFailure: writeFailure, frameCount: encoder.frameCount) else {
                encoder.clear()
                sessionState = .idle
                if Self.activeController === self { Self.activeController = nil }
                return
            }
        }
        let (panel, seg) = RecordingSaveCoordinator.makeSavePanelWithCompression(format: .gif)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let preset = ExportCompressionPreset(rawValue: seg.selectedSegment) ?? .original
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = encoder.writeGIF(to: url, preset: preset)
                let errMsg = encoder.lastErrorMessage
                Task { @MainActor in
                    if ok {
                        encoder.clear()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([url as NSURL])
                        self.sessionState = .idle
                        if Self.activeController === self { Self.activeController = nil }
                    } else {
                        let detail = errMsg ?? "请检查目标磁盘空间或目录写入权限。"
                        if encoder.canRetryExport,
                           RecordingSaveCoordinator.askRetrySaveAfterFailure(title: "GIF 导出失败", detail: detail) {
                            self.presentSavePanelForGIF()
                        } else {
                            if !encoder.canRetryExport {
                                RecordingSaveCoordinator.presentError(
                                    title: "GIF 导出失败",
                                    message: "\(detail)\n\n录制缓存已损坏，无法通过重试恢复。"
                                )
                            }
                            encoder.clear()
                            self.sessionState = .idle
                            if Self.activeController === self { Self.activeController = nil }
                        }
                    }
                }
            }
        } else {
            encoder.clear()
            sessionState = .idle
            if Self.activeController === self { Self.activeController = nil }
        }
    }

    @MainActor
    private func presentSavePanelForMP4() {
        guard let srcURL = tempMP4URL, FileManager.default.fileExists(atPath: srcURL.path) else {
            sessionState = .idle
            if Self.activeController === self { Self.activeController = nil }
            return
        }
        if let reason = interruptionReason {
            interruptionReason = nil
            RecordingSaveCoordinator.presentInterruptionNotice(title: "MP4 录制已自动停止", message: reason)
        }
        let (panel, seg) = RecordingSaveCoordinator.makeSavePanelWithCompression(format: .mp4)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let dstURL = panel.url {
            let preset = ExportCompressionPreset(rawValue: seg.selectedSegment) ?? .original
            MP4ExportCompressor.export(sourceURL: srcURL, to: dstURL, preset: preset) { [weak self] ok, err in
                guard let self = self else { return }
                if ok {
                    self.cleanupTempFiles()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([dstURL as NSURL])
                    self.sessionState = .idle
                    if Self.activeController === self { Self.activeController = nil }
                } else {
                    if RecordingSaveCoordinator.askRetrySaveAfterFailure(title: "视频导出失败", detail: err ?? "请检查目标磁盘空间或目录写入权限。") {
                        self.presentSavePanelForMP4()
                    } else {
                        self.cleanupTempFiles()
                        self.sessionState = .idle
                        if Self.activeController === self { Self.activeController = nil }
                    }
                }
            }
        } else {
            cleanupTempFiles()
            sessionState = .idle
            if Self.activeController === self { Self.activeController = nil }
        }
    }

    @MainActor
    private func cleanupTempFiles() {
        if let url = tempMP4URL {
            try? FileManager.default.removeItem(at: url)
            tempMP4URL = nil
        }
    }
}
