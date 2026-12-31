import AVFoundation
import CoreVideo
import Foundation

/// Standard AVAssetReader (YUV420) + AVAssetWriter (H.264 + audio passthrough) MP4 compressor.
/// Replaces the slow AVAssetExportSession black-box path without requiring hardware-only encoder flags.
enum MP4ExportCompressor {
    struct TargetSpec: Equatable {
        let width: Int
        let height: Int
        let bitrate: Int
    }

    static func isExportResultSuccessful(
        writerStatus: AVAssetWriter.Status,
        readerStatus: AVAssetReader.Status,
        aborted: Bool
    ) -> Bool {
        !aborted && writerStatus == .completed && readerStatus != .failed
    }

    static func computeTargetSpec(
        naturalSize: CGSize,
        estimatedDataRate: Float,
        preset: ExportCompressionPreset
    ) -> TargetSpec {
        let safeW = (naturalSize.width.isFinite && naturalSize.width > 0) ? naturalSize.width : 16
        let safeH = (naturalSize.height.isFinite && naturalSize.height > 0) ? naturalSize.height : 16
        var tw = safeW * preset.scaleMultiplier
        var th = safeH * preset.scaleMultiplier
        let longest = max(tw, th)
        if longest > preset.mp4MaxDimension && longest > 0 {
            let ratio = preset.mp4MaxDimension / longest
            tw *= ratio
            th *= ratio
        }
        let evenW = max(16, Int(tw.rounded()) & ~1)
        let evenH = max(16, Int(th.rounded()) & ~1)

        let safeRate = (estimatedDataRate.isFinite && estimatedDataRate > 100_000) ? Double(estimatedDataRate) : Double(evenW * evenH * 5)
        let targetBitrate = max(600_000, Int((safeRate * preset.mp4BitrateMultiplier).rounded()))
        return TargetSpec(width: evenW, height: evenH, bitrate: targetBitrate)
    }

    static func export(
        sourceURL: URL,
        to destinationURL: URL,
        preset: ExportCompressionPreset,
        completion: @escaping @Sendable @MainActor (Bool, String?) -> Void
    ) {
        let stagingURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".WeSnap_mp4_stage_\(UUID().uuidString).mp4")

        if preset == .original {
            Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
                    try ImageExportHelper.installStagedFile(stagingURL, at: destinationURL)
                    await MainActor.run { completion(true, nil) }
                } catch {
                    try? FileManager.default.removeItem(at: stagingURL)
                    let msg = error.localizedDescription
                    await MainActor.run { completion(false, msg) }
                }
            }
            return
        }

        Task.detached(priority: .userInitiated) {
            do {
                let asset = AVURLAsset(url: sourceURL)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard let videoTrack = videoTracks.first else {
                    throw NSError(domain: "WeSnap.MP4Export", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到视频轨道"])
                }
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                let naturalSize = try await videoTrack.load(.naturalSize)
                let preferredTransform = try await videoTrack.load(.preferredTransform)
                let estDataRate = try await videoTrack.load(.estimatedDataRate)

                let spec = computeTargetSpec(
                    naturalSize: naturalSize,
                    estimatedDataRate: estDataRate,
                    preset: preset
                )
                let evenW = spec.width
                let evenH = spec.height
                let targetBitrate = spec.bitrate

                let reader = try AVAssetReader(asset: asset)
                let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
                videoOut.alwaysCopiesSampleData = false
                guard reader.canAdd(videoOut) else {
                    throw NSError(domain: "WeSnap.MP4Export", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法配置视频解码器"])
                }
                reader.add(videoOut)

                let writer = try AVAssetWriter(outputURL: stagingURL, fileType: .mp4)
                writer.shouldOptimizeForNetworkUse = true
                let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: evenW,
                    AVVideoHeightKey: evenH,
                    AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: targetBitrate,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
                    ]
                ])
                videoIn.transform = preferredTransform
                videoIn.expectsMediaDataInRealTime = false
                guard writer.canAdd(videoIn) else {
                    throw NSError(domain: "WeSnap.MP4Export", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法配置视频编码器"])
                }
                writer.add(videoIn)

                var audioOut: AVAssetReaderTrackOutput?
                var audioIn: AVAssetWriterInput?
                if let aTrack = audioTracks.first {
                    let aOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: nil)
                    aOut.alwaysCopiesSampleData = false
                    let audioFormatHint = try? await aTrack.load(.formatDescriptions).first
                    let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormatHint)
                    aIn.expectsMediaDataInRealTime = false
                    guard reader.canAdd(aOut) && writer.canAdd(aIn) else {
                        throw NSError(domain: "WeSnap.MP4Export", code: -5, userInfo: [NSLocalizedDescriptionKey: "无法保留原视频音频轨道"])
                    }
                    reader.add(aOut)
                    writer.add(aIn)
                    audioOut = aOut
                    audioIn = aIn
                }

                guard reader.startReading() else {
                    throw reader.error ?? NSError(domain: "WeSnap.MP4Export", code: -4, userInfo: [NSLocalizedDescriptionKey: "转码读取启动失败"])
                }
                guard writer.startWriting() else {
                    reader.cancelReading()
                    throw writer.error ?? NSError(domain: "WeSnap.MP4Export", code: -4, userInfo: [NSLocalizedDescriptionKey: "转码写入启动失败"])
                }
                writer.startSession(atSourceTime: .zero)

                final class PumpCoordinator: @unchecked Sendable {
                    let reader: AVAssetReader
                    let writer: AVAssetWriter
                    let videoOut: AVAssetReaderTrackOutput
                    let videoIn: AVAssetWriterInput
                    let audioOut: AVAssetReaderTrackOutput?
                    let audioIn: AVAssetWriterInput?
                    let group = DispatchGroup()
                    private var videoFinished = false
                    private var audioFinished: Bool
                    private var aborted = false
                    var wasAborted: Bool { aborted }

                    init(
                        reader: AVAssetReader,
                        writer: AVAssetWriter,
                        videoOut: AVAssetReaderTrackOutput,
                        videoIn: AVAssetWriterInput,
                        audioOut: AVAssetReaderTrackOutput?,
                        audioIn: AVAssetWriterInput?
                    ) {
                        self.reader = reader
                        self.writer = writer
                        self.videoOut = videoOut
                        self.videoIn = videoIn
                        self.audioOut = audioOut
                        self.audioIn = audioIn
                        self.audioFinished = (audioIn == nil)
                    }

                    func finishVideoLocked() {
                        guard !videoFinished else { return }
                        videoFinished = true
                        if writer.status == .writing {
                            videoIn.markAsFinished()
                        }
                        group.leave()
                    }

                    func finishAudioLocked() {
                        guard !audioFinished else { return }
                        audioFinished = true
                        if writer.status == .writing {
                            audioIn?.markAsFinished()
                        }
                        group.leave()
                    }

                    func abortAllLocked() {
                        guard !aborted else { return }
                        aborted = true
                        if reader.status == .reading {
                            reader.cancelReading()
                        }
                        finishVideoLocked()
                        finishAudioLocked()
                    }

                    func pumpVideo() {
                        guard !videoFinished else { return }
                        if aborted || writer.status != .writing {
                            abortAllLocked()
                            return
                        }
                        while videoIn.isReadyForMoreMediaData {
                            if let sample = videoOut.copyNextSampleBuffer() {
                                if !videoIn.append(sample) {
                                    abortAllLocked()
                                    return
                                }
                            } else {
                                if reader.status == .failed {
                                    abortAllLocked()
                                } else {
                                    finishVideoLocked()
                                }
                                return
                            }
                        }
                    }

                    func pumpAudio() {
                        guard !audioFinished, let aOut = audioOut, let aIn = audioIn else { return }
                        if aborted || writer.status != .writing {
                            abortAllLocked()
                            return
                        }
                        while aIn.isReadyForMoreMediaData {
                            if let sample = aOut.copyNextSampleBuffer() {
                                if !aIn.append(sample) {
                                    abortAllLocked()
                                    return
                                }
                            } else {
                                if reader.status == .failed {
                                    abortAllLocked()
                                } else {
                                    finishAudioLocked()
                                }
                                return
                            }
                        }
                    }
                }

                let pumpQueue = DispatchQueue(label: "com.wesnap.mp4.export.pump", qos: .userInitiated)
                let coord = PumpCoordinator(
                    reader: reader,
                    writer: writer,
                    videoOut: videoOut,
                    videoIn: videoIn,
                    audioOut: audioOut,
                    audioIn: audioIn
                )

                coord.group.enter()
                if audioIn != nil {
                    coord.group.enter()
                }

                videoIn.requestMediaDataWhenReady(on: pumpQueue) {
                    coord.pumpVideo()
                }
                audioIn?.requestMediaDataWhenReady(on: pumpQueue) {
                    coord.pumpAudio()
                }

                let didAbort: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    coord.group.notify(queue: pumpQueue) {
                        let aborted = coord.wasAborted
                        if !aborted && coord.writer.status == .writing {
                            coord.writer.finishWriting {
                                cont.resume(returning: false)
                            }
                        } else {
                            coord.writer.cancelWriting()
                            cont.resume(returning: true)
                        }
                    }
                }

                let ok = Self.isExportResultSuccessful(
                    writerStatus: writer.status,
                    readerStatus: reader.status,
                    aborted: didAbort
                )
                if ok {
                    try ImageExportHelper.installStagedFile(stagingURL, at: destinationURL)
                    await MainActor.run { completion(true, nil) }
                } else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    let errMsg = writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "导出压缩失败"
                    await MainActor.run { completion(false, errMsg) }
                }
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
                let msg = error.localizedDescription
                await MainActor.run { completion(false, msg) }
            }
        }
    }
}
