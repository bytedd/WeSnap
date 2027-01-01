import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

enum RecordingAudioSource: Equatable { case system, microphone }

/// Fixed-size timestamped stereo ring buffer; a single AAC writer receives only
/// the mixed output, never interleaved packets from independent capture clocks.
struct RecordingAudioMixer {
    static let sampleRate: Int32 = 48_000
    static let blockFrames = 960 // 20 ms
    static let capacityFrames = 96_000 // at most two seconds of pending PCM
    static let maximumWaitFrames = 12_000 // tolerate 250 ms of callback skew

    private let includeSystem: Bool
    private var system = [Float](repeating: 0, count: RecordingAudioMixer.capacityFrames * 2)
    private var microphone = [Float](repeating: 0, count: RecordingAudioMixer.capacityFrames * 2)
    private(set) var nextFrame: Int64 = 0
    private(set) var systemEnd: Int64 = 0
    private(set) var microphoneEnd: Int64 = 0
    let origin: CMTime

    init(origin: CMTime, includeSystem: Bool) {
        self.origin = origin
        self.includeSystem = includeSystem
    }

    func frameIndex(for pts: CMTime) -> Int64? {
        let offset = CMTimeSubtract(pts, origin)
        guard offset.isNumeric else { return nil }
        return CMTimeConvertScale(offset, timescale: Self.sampleRate, method: .roundHalfAwayFromZero).value
    }

    /// Returns false rather than silently growing memory or dropping future
    /// audio when encoding falls behind or the capture timestamp discontinuously jumps.
    mutating func append(_ samples: [Float], source: RecordingAudioSource, startFrame: Int64) -> Bool {
        guard samples.count.isMultiple(of: 2) else { return false }
        let count = samples.count / 2
        let (end, overflow) = startFrame.addingReportingOverflow(Int64(count))
        guard !overflow else { return false }
        guard end > nextFrame else { return true } // stale / before video start
        guard end - nextFrame <= Int64(Self.capacityFrames), startFrame <= end else { return false }
        let first = Int(max(0, nextFrame - startFrame))
        guard first < count else { return true }
        for i in first..<count {
            let ring = Int((startFrame + Int64(i)) % Int64(Self.capacityFrames)) * 2
            if source == .system {
                system[ring] = samples[i * 2]
                system[ring + 1] = samples[i * 2 + 1]
            } else {
                microphone[ring] = samples[i * 2]
                microphone[ring + 1] = samples[i * 2 + 1]
            }
        }
        if source == .system { systemEnd = max(systemEnd, end) }
        else { microphoneEnd = max(microphoneEnd, end) }
        return true
    }

    var latestFrame: Int64 { max(systemEnd, microphoneEnd) }

    /// When both sources are enabled, wait for both watermarks, or allow the
    /// leading source to advance only after the bounded jitter interval.
    var readyThrough: Int64 {
        guard includeSystem else { return microphoneEnd }
        return max(min(systemEnd, microphoneEnd), latestFrame - Int64(Self.maximumWaitFrames))
    }

    mutating func takeBlock(through limit: Int64, finishing: Bool = false) -> (pts: CMTime, samples: [Float])? {
        let count = min(Int64(Self.blockFrames), limit - nextFrame)
        guard count > 0, finishing || count == Int64(Self.blockFrames) else { return nil }
        let start = nextFrame
        var samples = [Float](repeating: 0, count: Int(count) * 2)
        for i in 0..<Int(count) {
            let ring = Int((start + Int64(i)) % Int64(Self.capacityFrames)) * 2
            // Headroom when both sources are selected prevents clipping.
            for channel in 0..<2 {
                let sum = includeSystem ? (system[ring + channel] + microphone[ring + channel]) * 0.5 : microphone[ring + channel]
                samples[i * 2 + channel] = max(-1, min(1, sum.isFinite ? sum : 0))
                system[ring + channel] = 0
                microphone[ring + channel] = 0
            }
        }
        nextFrame += count
        return (CMTimeAdd(origin, CMTime(value: start, timescale: Self.sampleRate)), samples)
    }

    /// Decode native linear PCM and convert to normalized, interleaved 48 kHz
    /// stereo. Mono is duplicated; multichannel devices use their first two channels.
    /// Frame positions are derived from capture timestamps (not callback arrival time).
    static func stereoSamples(from buffer: CMSampleBuffer) -> [Float]? {
        guard let desc = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format = AVAudioFormat(streamDescription: asbd),
              format.sampleRate.isFinite, format.sampleRate > 0,
              format.channelCount > 0 else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(buffer)
        guard frameCount > 0, frameCount <= 96_000,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(frameCount)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(frameCount), into: pcm.mutableAudioBufferList) == noErr else { return nil }
        let count = Int((Double(frameCount) * Double(sampleRate) / format.sampleRate).rounded())
        guard count > 0, count <= capacityFrames else { return nil }
        let stride = pcm.stride
        let channelCount = Int(format.channelCount)
        let interleaved = format.isInterleaved
        func value(_ frame: Int, _ channel: Int) -> Float {
            let c = min(channel, channelCount - 1)
            let plane = interleaved ? 0 : c
            let index = frame * stride + (interleaved ? c : 0)
            if let data = pcm.floatChannelData { return data[plane][index] }
            if let data = pcm.int16ChannelData { return Float(data[plane][index]) / 32_768 }
            if let data = pcm.int32ChannelData { return Float(data[plane][index]) / 2_147_483_648 }
            return 0
        }
        guard pcm.floatChannelData != nil || pcm.int16ChannelData != nil || pcm.int32ChannelData != nil else { return nil }
        let ratio = format.sampleRate / Double(sampleRate)
        var samples = [Float](repeating: 0, count: count * 2)
        for i in 0..<count {
            let position = Double(i) * ratio
            let first = min(frameCount - 1, Int(position))
            let second = min(frameCount - 1, first + 1)
            let fraction = Float(position - Double(first))
            for c in 0..<2 {
                let a = value(first, c)
                let b = value(second, c)
                samples[i * 2 + c] = a + (b - a) * fraction
            }
        }
        return samples
    }

    static func makeSampleBuffer(samples: [Float], pts: CMTime) -> CMSampleBuffer? {
        let frameCount = samples.count / 2
        guard frameCount > 0, samples.count.isMultiple(of: 2) else { return nil }
        let byteCount = samples.count * MemoryLayout<Float>.stride
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDescription) == noErr,
              let formatDescription else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let status = samples.withUnsafeBytes { raw -> OSStatus in
            guard let address = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: address, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard status == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: sampleRate), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleSize = 8
        var output: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription, sampleCount: frameCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &output) == noErr else { return nil }
        return output
    }
}
