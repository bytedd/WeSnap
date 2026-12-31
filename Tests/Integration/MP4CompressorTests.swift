import AVFoundation
import Foundation

enum MP4CompressorTests {
    @MainActor
    static func exportMP4Blocking(
        sourceURL: URL,
        destinationURL: URL,
        preset: ExportCompressionPreset,
        timeout: TimeInterval = 15.0
    ) -> (ok: Bool, error: String?)? {
        var result: (Bool, String?)? = nil
        MP4ExportCompressor.export(sourceURL: sourceURL, to: destinationURL, preset: preset) { ok, err in
            result = (ok, err)
        }
        expectEventually(timeout: timeout, "MP4ExportCompressor(\(preset)) must complete") {
            result != nil
        }
        return result
    }

    @MainActor
    static func loadVideoDimensions(at url: URL) -> CGSize? {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var _size: CGSize?
            private var _done = false

            var size: CGSize? {
                get { lock.withLock { _size } }
                set { lock.withLock { _size = newValue } }
            }
            var done: Bool {
                get { lock.withLock { _done } }
                set { lock.withLock { _done = newValue } }
            }
        }
        let box = Box()
        Task.detached {
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let sz = try? await track.load(.naturalSize) {
                box.size = sz
            }
            box.done = true
        }
        expectEventually(timeout: 5.0, "AVURLAsset track inspection must finish") { box.done }
        return box.size
    }

    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "MP4ExportCompressor.computeTargetSpec: scale, max-dimension cap, even alignment & bitrate floor") {
            let bal4K = MP4ExportCompressor.computeTargetSpec(
                naturalSize: CGSize(width: 3840, height: 2160),
                estimatedDataRate: 12_000_000,
                preset: .balanced
            )
            expectEqual(bal4K.width, 1080, "Balanced 4K longest edge must cap at 1080")
            expectEqual(bal4K.height, 608, "Balanced 4K height must maintain aspect ratio & even alignment")
            expect(bal4K.width % 2 == 0 && bal4K.height % 2 == 0)
            expectEqual(bal4K.bitrate, 6_600_000)

            let cmpOdd = MP4ExportCompressor.computeTargetSpec(
                naturalSize: CGSize(width: 301, height: 201),
                estimatedDataRate: 50_000, // below threshold -> fallback formula, then clamped to >= 600_000
                preset: .compact
            )
            expectEqual(cmpOdd.width, 150)
            expectEqual(cmpOdd.height, 100)
            expectEqual(cmpOdd.bitrate, 600_000, "Bitrate must never drop below 600_000 bps floor")

            let tiny = MP4ExportCompressor.computeTargetSpec(
                naturalSize: CGSize(width: 10, height: 10),
                estimatedDataRate: 0,
                preset: .compact
            )
            expect(tiny.width >= 16 && tiny.height >= 16, "Even dimensions must stay >= 16")
        }

        r.register(.integration, "MP4ExportCompressor: original atomic copy/overwrite & corrupt/missing source staging cleanup") {
            try withTempDirectory { dir in
                // 1. Original preset atomic copy & destination overwrite (zero codec XPC dependency)
                let srcURL = dir.appendingPathComponent("src_orig.mp4")
                let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
                try payload.write(to: srcURL)

                let dstURL = dir.appendingPathComponent("dst_orig.mp4")
                try Data("old-stale-content".utf8).write(to: dstURL)

                let origRes = try require(exportMP4Blocking(sourceURL: srcURL, destinationURL: dstURL, preset: .original))
                expect(origRes.ok && origRes.error == nil, "Original atomic copy/replace must succeed")
                expectEqual(try Data(contentsOf: dstURL), payload, "Replaced destination bytes must match source exactly")

                let newDestination = dir.appendingPathComponent("new_orig.mp4")
                let newRes = try require(exportMP4Blocking(sourceURL: srcURL, destinationURL: newDestination, preset: .original))
                expect(newRes.ok, "Original export must also create a new destination")
                expectEqual(try Data(contentsOf: newDestination), payload)

                // 2. Corrupt MP4 fails cleanly without creating destination or leaking staging files
                let corruptURL = dir.appendingPathComponent("corrupt.mp4")
                try Data("not-a-valid-mp4-container".utf8).write(to: corruptURL)
                let failedDst = dir.appendingPathComponent("failed_out.mp4")

                let corruptRes = try require(exportMP4Blocking(sourceURL: corruptURL, destinationURL: failedDst, preset: .balanced))
                expect(!corruptRes.ok, "Corrupt MP4 source must fail cleanly")
                expect(!(corruptRes.error ?? "").isEmpty, "Failed MP4 export must report descriptive error")
                expect(!FileManager.default.fileExists(atPath: failedDst.path), "Failed export must not leave partial destination file")

                // 3. Missing source on .original fails cleanly
                let missingRes = try require(exportMP4Blocking(
                    sourceURL: dir.appendingPathComponent("missing.mp4"),
                    destinationURL: failedDst,
                    preset: .original
                ))
                expect(!missingRes.ok, "Missing MP4 source on .original must fail cleanly")

                let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".WeSnap_mp4_stage_") }
                expectEqual(leftovers.count, 0, "No .WeSnap_mp4_stage_* files may remain after success or failure")
            }
        }

        r.register(.unit, "MP4ExportCompressor: aborted export is never reported successful") {
            expect(!MP4ExportCompressor.isExportResultSuccessful(
                writerStatus: .completed, readerStatus: .completed, aborted: true
            ), "An explicitly aborted pump must fail even if the writer reaches .completed")
            expect(MP4ExportCompressor.isExportResultSuccessful(
                writerStatus: .completed, readerStatus: .completed, aborted: false
            ))
            expect(!MP4ExportCompressor.isExportResultSuccessful(
                writerStatus: .failed, readerStatus: .completed, aborted: false
            ))
            expect(!MP4ExportCompressor.isExportResultSuccessful(
                writerStatus: .completed, readerStatus: .failed, aborted: false
            ))
        }

        r.register(.e2e, "MP4ExportCompressor (Live H.264 Codec): balanced & compact real VideoToolbox transcode") {
            try withTempDirectory { dir in
                let srcURL = dir.appendingPathComponent("source.mp4")
                do {
                    try makeSyntheticMP4(at: srcURL, width: 160, height: 120, frameCount: 4, fps: 15)
                } catch let nsErr as NSError where nsErr.domain == AVFoundationErrorDomain && nsErr.code == -11834 {
                    try skipOrFailInStrictEnv("H.264 VideoToolbox encoder XPC unavailable in sandboxed CLI")
                }

                let balURL = dir.appendingPathComponent("out_bal.mp4")
                let balRes = try require(exportMP4Blocking(sourceURL: srcURL, destinationURL: balURL, preset: .balanced))
                expect(balRes.ok && balRes.error == nil, "Balanced MP4 transcode must succeed (err=\(balRes.error ?? "nil"))")
                let balSize = try require(loadVideoDimensions(at: balURL))
                expectEqual(Int(balSize.width.rounded()), 120)
                expectEqual(Int(balSize.height.rounded()), 90)

                let cmpURL = dir.appendingPathComponent("out_cmp.mp4")
                let cmpRes = try require(exportMP4Blocking(sourceURL: srcURL, destinationURL: cmpURL, preset: .compact))
                expect(cmpRes.ok && cmpRes.error == nil, "Compact MP4 transcode must succeed (err=\(cmpRes.error ?? "nil"))")
                let cmpSize = try require(loadVideoDimensions(at: cmpURL))
                expectEqual(Int(cmpSize.width.rounded()), 80)
                expectEqual(Int(cmpSize.height.rounded()), 60)

                let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".WeSnap_mp4_stage_") }
                expectEqual(leftovers.count, 0)
            }
        }
    }
}
