import Cocoa
import CoreMedia
import CoreVideo

enum RecordingLogicTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.unit, "Recording audio: four independent source combinations and GIF always silent") {
            expectEqual(RecordingAudioSelection.all.count, 4)
            for selection in RecordingAudioSelection.all {
                let options = RecordingOptions(format: .mp4, captureSystemAudio: selection.system,
                    captureMicrophone: selection.microphone, microphoneDeviceID: "example", maskRegions: [],
                    watermarkConfig: .default, watermarkOverride: nil)
                expectEqual(options.audioSelection, selection)
                expectEqual(options.microphoneDeviceID, selection.microphone ? "example" : nil)
                let gif = RecordingOptions(format: .gif, captureSystemAudio: selection.system,
                    captureMicrophone: selection.microphone, microphoneDeviceID: "example", maskRegions: [],
                    watermarkConfig: .default, watermarkOverride: nil)
                expectEqual(gif.audioSelection, .silent)
                expect(gif.microphoneDeviceID == nil)
            }
        }

        r.register(.unit, "Recording audio mixer: overlap, pre-session trim, monotonic PCM and bounded lag") {
            let origin = CMTime(value: 10, timescale: 1)
            var mixer = RecordingAudioMixer(origin: origin, includeSystem: true)
            let n = RecordingAudioMixer.blockFrames
            expect(mixer.append([Float](repeating: 0.5, count: (n + 2) * 2), source: .system, startFrame: -2))
            expectEqual(mixer.readyThrough, 0)
            expect(mixer.append([Float](repeating: 0.25, count: n * 2), source: .microphone, startFrame: 0))
            let ready = mixer.readyThrough
            let mixed = try require(mixer.takeBlock(through: ready))
            expectEqual(CMTimeCompare(mixed.pts, origin), 0)
            expectEqual(mixed.samples.count, n * 2)
            expect(mixed.samples.allSatisfy { abs($0 - 0.375) < 0.0001 })
            let buffer = try require(RecordingAudioMixer.makeSampleBuffer(samples: mixed.samples, pts: mixed.pts))
            let decoded = try require(RecordingAudioMixer.stereoSamples(from: buffer))
            expectEqual(decoded.count, n * 2)
            expect(decoded.allSatisfy { abs($0 - 0.375) < 0.0001 })
            expectEqual(mixer.frameIndex(for: CMTimeAdd(origin, CMTime(value: Int64(n), timescale: 48_000))), Int64(n))
            let oversized = RecordingAudioMixer.capacityFrames + n + 1
            expect(!mixer.append([0.5, 0.5], source: .microphone, startFrame: Int64(oversized)),
                   "Writer lag must fail boundedly, not grow memory")
            // Mic-only mode preserves amplitude and supports a partial final block.
            var micOnly = RecordingAudioMixer(origin: origin, includeSystem: false)
            expect(micOnly.append([0.75, -0.25, 0.5, -0.5], source: .microphone, startFrame: 0))
            let micReady = micOnly.readyThrough
            let partial = try require(micOnly.takeBlock(through: micReady, finishing: true))
            expectEqual(partial.samples, [0.75, -0.25, 0.5, -0.5])
            expectEqual(micOnly.nextFrame, 2)
            // A missing/late mic must not grow queues or overwrite previously emitted audio.
            var delayed = RecordingAudioMixer(origin: origin, includeSystem: true)
            let skew = RecordingAudioMixer.maximumWaitFrames
            let leading = skew + n
            expect(delayed.append([Float](repeating: 0.8, count: leading * 2), source: .system, startFrame: 0))
            expectEqual(delayed.readyThrough, Int64(n))
            let firstLimit = delayed.readyThrough
            let first = try require(delayed.takeBlock(through: firstLimit))
            expect(first.samples.allSatisfy { abs($0 - 0.4) < 0.0001 })
            expect(delayed.append([Float](repeating: 1, count: n * 2), source: .microphone, startFrame: 0))
            expectEqual(delayed.nextFrame, Int64(n), "Old microphone frames cannot regress the cursor")
            // Sustain many ring wraps to ensure no stale audio survives.
            var ring = RecordingAudioMixer(origin: origin, includeSystem: false)
            for blockIndex in 0..<250 {
                let tone: Float = blockIndex.isMultiple(of: 2) ? 0.25 : -0.5
                expect(ring.append([Float](repeating: tone, count: n * 2), source: .microphone,
                                   startFrame: Int64(blockIndex * n)))
                let limit = ring.readyThrough
                let block = try require(ring.takeBlock(through: limit))
                expect(block.samples.allSatisfy { $0 == tone })
            }
            expectEqual(ring.nextFrame, Int64(n * 250))
        }

        r.register(.unit, "FastFrameHash: distinguishes changed frames & handles zero dimensions") {
            let w = 160, h = 120
            let bufA = [UInt8](repeating: 120, count: w * h * 4)
            var bufB = bufA
            for y in 20..<70 {
                for x in 30..<100 {
                    let off = (y * w + x) * 4
                    bufB[off] = 240; bufB[off + 1] = 40; bufB[off + 2] = 60; bufB[off + 3] = 255
                }
            }
            let hA = bufA.withUnsafeBufferPointer { FastFrameHash.bgraStrideHash64($0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) }
            let hB = bufB.withUnsafeBufferPointer { FastFrameHash.bgraStrideHash64($0.baseAddress!, width: w, height: h, bytesPerRow: w * 4) }
            expectNotEqual(hA, hB, "Stride hash must distinguish visibly different frames")

            let hZero = bufA.withUnsafeBufferPointer { FastFrameHash.bgraStrideHash64($0.baseAddress!, width: 0, height: h, bytesPerRow: 0) }
            expectEqual(hZero, 0, "Zero width must safely return 0")
        }

        r.register(.unit, "RecordingFrameProcessor: memset_pattern4 BGRA exactness, Z-order & anti-Depix ROI isolation") {
            let w = 137, h = 91 // intentionally odd dimensions
            let bpr = w * 4 + 16 // non-trivial row padding
            var buf = [UInt8](repeating: 0xAA, count: h * bpr)
            let targetBGRA: (UInt8, UInt8, UInt8, UInt8) = (0x12, 0x34, 0x56, 0xFF)
            let opts = RecordingOptions(
                format: .mp4,
                captureSystemAudio: false,
                maskRegions: [RecordingMaskRegion(rectNormalized: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5), isSolid: true, solidBGRA: targetBGRA)],
                watermarkConfig: .default,
                watermarkOverride: nil
            )
            let proc = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)
            buf.withUnsafeMutableBufferPointer { proc.processInPlaceBGRA($0.baseAddress!, width: w, height: h, bytesPerRow: bpr) }

            expect(buf[0] == 0xAA && buf[1] == 0xAA && buf[2] == 0xAA && buf[3] == 0xAA, "Pixels outside solid ROI must remain untouched")
            let cx = w / 2, cy = h / 2
            let off = cy * bpr + cx * 4
            expect(
                buf[off] == 0x12 && buf[off + 1] == 0x34 && buf[off + 2] == 0x56 && buf[off + 3] == 0xFF,
                "memset_pattern4 solid mask must write exact BGRA bytes"
            )

            // Z-order: mosaic drawn first, solid blue drawn on top -> overlapping center must be exact solid blue.
            let rw = 160, rh = 120
            var zBuf1 = [UInt8](repeating: 200, count: rw * rh * 4)
            var zBuf2 = zBuf1
            let zRegions: [RecordingMaskRegion] = [
                RecordingMaskRegion(rectNormalized: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), isSolid: false, blockSize: 16),
                RecordingMaskRegion(rectNormalized: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4), isSolid: true, solidBGRA: (242, 150, 33, 255))
            ]
            let zOpts = RecordingOptions(format: .gif, captureSystemAudio: false, maskRegions: zRegions, watermarkConfig: .default, watermarkOverride: nil)
            let p1 = RecordingFrameProcessor(options: zOpts, scaleFactor: 1.0)
            let p2 = RecordingFrameProcessor(options: zOpts, scaleFactor: 1.0)
            zBuf1.withUnsafeMutableBufferPointer { p1.processInPlaceBGRA($0.baseAddress!, width: rw, height: rh, bytesPerRow: rw * 4) }
            zBuf2.withUnsafeMutableBufferPointer { p2.processInPlaceBGRA($0.baseAddress!, width: rw, height: rh, bytesPerRow: rw * 4) }

            let zCenterOff = ((rh / 2) * rw + (rw / 2)) * 4
            expect(
                zBuf1[zCenterOff] == 242 && zBuf1[zCenterOff + 1] == 150 && zBuf1[zCenterOff + 2] == 33 && zBuf1[zCenterOff + 3] == 255,
                "Top solid region must win over underlying pixel mosaic in overlapping center"
            )
            expectNotEqual(zBuf1, zBuf2, "Surrounding pixel mosaic must remain non-deterministic anti-Depix across passes")

            // A mosaic block crossing a solid-mask boundary must average the known cover
            // color, never the original sensitive pixels hidden beneath the solid mask.
            let bw = 64, bh = 32
            var privacyBuf = [UInt8](repeating: 10, count: bw * bh * 4)
            for i in stride(from: 3, to: privacyBuf.count, by: 4) { privacyBuf[i] = 255 }
            let privacyRegions: [RecordingMaskRegion] = [
                RecordingMaskRegion(
                    rectNormalized: CGRect(x: 0, y: 0, width: 0.125, height: 1),
                    isSolid: true,
                    solidBGRA: (0, 0, 255, 255)
                ),
                RecordingMaskRegion(
                    rectNormalized: CGRect(x: 0, y: 0, width: 1, height: 1),
                    isSolid: false,
                    blockSize: 16
                )
            ]
            let privacyOpts = RecordingOptions(
                format: .gif, captureSystemAudio: false, maskRegions: privacyRegions,
                watermarkConfig: .default, watermarkOverride: nil
            )
            let privacyProc = RecordingFrameProcessor(options: privacyOpts, scaleFactor: 1.0)
            privacyBuf.withUnsafeMutableBufferPointer {
                privacyProc.processInPlaceBGRA($0.baseAddress!, width: bw, height: bh, bytesPerRow: bw * 4)
            }
            let solidOff = (8 * bw + 4) * 4
            expect(
                privacyBuf[solidOff] == 0 && privacyBuf[solidOff + 1] == 0
                    && privacyBuf[solidOff + 2] == 255 && privacyBuf[solidOff + 3] == 255,
                "Solid mask must remain the exact final top layer after mosaic processing"
            )
            let boundaryBlockOff = (8 * bw + 12) * 4
            let boundaryRed = Int(privacyBuf[boundaryBlockOff + 2])
            expect(
                boundaryRed >= 100,
                "Mosaic block straddling the solid boundary must only sample the known cover color (red=\(boundaryRed))"
            )
        }

        r.register(.unit, "RecordingFrameProcessor: mosaic-before-watermark ordering & copyAndProcess(CVPixelBuffer)") {
            let w = 240, h = 160
            var wmCfg = WatermarkConfig.default
            wmCfg.enabledForMP4OrGIFTest(format: .mp4)
            wmCfg.kind = .text
            wmCfg.text = "TOP"
            wmCfg.textColorHex = "#FFFFFF"
            wmCfg.strokeEnabled = true
            wmCfg.strokeColorHex = "#000000"
            wmCfg.opacity = 1.0
            wmCfg.defaultPosition = .center

            // Cover ENTIRE frame with solid pure green mask; watermark MUST still render cleanly on top of the mask!
            let fullGreenMask = RecordingMaskRegion(
                rectNormalized: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0),
                isSolid: true,
                solidBGRA: (0, 220, 0, 255)
            )
            let opts = RecordingOptions(
                format: .mp4,
                captureSystemAudio: false,
                maskRegions: [fullGreenMask],
                watermarkConfig: wmCfg,
                watermarkOverride: nil
            )
            let proc = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)
            proc.prepareWatermarkOverlay(pixelSize: CGSize(width: w, height: h))

            let srcPB = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 64, fillBGRA: (255, 255, 255, 255)))
            let dstPB = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (0, 0, 0, 255)))
            expect(proc.copyAndProcess(from: srcPB, to: dstPB), "copyAndProcess with mismatched bytesPerRow alignments must succeed")

            CVPixelBufferLockBaseAddress(dstPB, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(dstPB, .readOnly) }
            let base = try require(CVPixelBufferGetBaseAddress(dstPB)?.assumingMemoryBound(to: UInt8.self))
            let bpr = CVPixelBufferGetBytesPerRow(dstPB)

            // Corner pixel (0,0) must be solid green mask (0, 220, 0, 255).
            expect(base[0] == 0 && base[1] == 220 && base[2] == 0 && base[3] == 255, "Corner pixel must receive solid green mask")

            // Center region must contain non-green watermark pixels (proving watermark blends AFTER mask).
            var watermarkPixels = 0
            for y in (h / 4)..<(3 * h / 4) {
                let row = base + y * bpr
                for x in (w / 4)..<(3 * w / 4) {
                    let off = x * 4
                    if row[off] != 0 || row[off + 1] != 220 || row[off + 2] != 0 {
                        watermarkPixels += 1
                    }
                }
            }
            expect(watermarkPixels > 40, "Watermark must render ON TOP of full-frame solid mask (got \(watermarkPixels) blended pixels)")
        }

        r.register(.unit, "RecordingOptions & RecordingCaptureGeometry: format activation, SCK coords & even H.264 sizing") {
            var cfg = WatermarkConfig.default
            cfg.enabledForGIF = true
            let gifOpts = RecordingOptions(format: .gif, captureSystemAudio: false, maskRegions: [], watermarkConfig: cfg, watermarkOverride: nil)
            let mp4Opts = RecordingOptions(format: .mp4, captureSystemAudio: false, maskRegions: [], watermarkConfig: cfg, watermarkOverride: nil)
            expect(gifOpts.watermarkActiveForFormat, "GIF format must activate when enabledForGIF == true")
            expect(!mp4Opts.watermarkActiveForFormat, "MP4 format must remain off when only enabledForGIF == true")

            let forcedOverride = WatermarkSessionOverride(forceEnabledForSession: true)
            let forcedMP4 = RecordingOptions(format: .mp4, captureSystemAudio: false, maskRegions: [], watermarkConfig: cfg, watermarkOverride: forcedOverride)
            expect(!forcedMP4.watermarkActiveForFormat, "Position-only session edits must never bypass format switch")

            // AppKit bottom-left (x=100, y=50, w=301, h=201) on 1440x900 display -> SCK top-left y = 900 - 251 = 649
            let gifGeom = RecordingCaptureGeometry.compute(
                displaySize: CGSize(width: 1440, height: 900),
                screenFrameHeight: 900,
                selectionRectLocal: CGRect(x: 100, y: 50, width: 301, height: 201),
                format: .gif,
                scaleFactor: 2.0
            )
            expectEqual(gifGeom.sourceRect, CGRect(x: 100, y: 649, width: 301, height: 201))
            expectEqual(gifGeom.pixelWidth, 300, "GIF 1x odd width 301 must round down to even 300")
            expectEqual(gifGeom.pixelHeight, 200, "GIF 1x odd height 201 must round down to even 200")

            let mp4Geom = RecordingCaptureGeometry.compute(
                displaySize: CGSize(width: 1440, height: 900),
                screenFrameHeight: 900,
                selectionRectLocal: CGRect(x: 100, y: 50, width: 301, height: 201),
                format: .mp4,
                scaleFactor: 2.0
            )
            expectEqual(mp4Geom.pixelWidth, 602, "MP4 Retina 2x width must preserve 2x even pixel dimensions")
            expectEqual(mp4Geom.pixelHeight, 402)
            expect(mp4Geom.pixelWidth % 2 == 0 && mp4Geom.pixelHeight % 2 == 0, "H.264 dimensions must always be even")

            // Out-of-bounds tiny selection must clamp safely to >= 16x16 within display bounds.
            let clampedGeom = RecordingCaptureGeometry.compute(
                displaySize: CGSize(width: 1440, height: 900),
                screenFrameHeight: 900,
                selectionRectLocal: CGRect(x: 1435, y: -20, width: 5, height: 5),
                format: .mp4,
                scaleFactor: 1.0
            )
            expect(clampedGeom.pixelWidth >= 16 && clampedGeom.pixelHeight >= 16)
            expect(clampedGeom.sourceRect.maxX <= 1440 && clampedGeom.sourceRect.maxY <= 900)
        }

        r.register(.unit, "MP4TimestampGate: monotonic PTS enforcement, VFR static skip & 1.0s heartbeat") {
            var gate = MP4TimestampGate(heartbeatIntervalSeconds: 1.0)
            let t0 = CMTime(seconds: 10.0, preferredTimescale: 600)
            let t02 = CMTime(seconds: 10.2, preferredTimescale: 600)
            let t11 = CMTime(seconds: 11.1, preferredTimescale: 600)
            let tBack = CMTime(seconds: 9.5, preferredTimescale: 600)

            expect(!gate.shouldAcceptVideo(pts: .invalid, isBitIdentical: { false }), "Invalid video PTS must be rejected")
            expect(gate.shouldAcceptVideo(pts: t0, isBitIdentical: { true }), "First valid video frame must always be accepted")
            gate.beginSession(at: t0)
            gate.recordAppendedVideo(pts: t0)

            expect(!gate.shouldAcceptVideo(pts: t0, isBitIdentical: { false }), "Duplicate video PTS must be rejected")
            expect(!gate.shouldAcceptVideo(pts: tBack, isBitIdentical: { false }), "Regressing video PTS must be rejected")
            expect(!gate.shouldAcceptVideo(pts: t02, isBitIdentical: { true }), "Bit-identical static frame within 1.0s must be skipped")
            expect(gate.shouldAcceptVideo(pts: t02, isBitIdentical: { false }), "Changed frame within 1.0s must be accepted")
            expect(gate.shouldAcceptVideo(pts: t11, isBitIdentical: { true }), "Bit-identical frame >= 1.0s must pass as VFR heartbeat")
            gate.recordAppendedVideo(pts: t11)

            // Audio PTS gating: must be >= sessionStartPTS and strictly increasing.
            expect(!gate.shouldAcceptAudio(pts: tBack), "Audio PTS before sessionStartPTS must be dropped")
            expect(gate.shouldAcceptAudio(pts: t0), "Audio PTS == sessionStartPTS must be accepted")
            gate.recordAppendedAudio(pts: t0)
            expect(!gate.shouldAcceptAudio(pts: t0), "Duplicate audio PTS must be dropped")
            let tAudioEnd = CMTime(seconds: 11.5, preferredTimescale: 600)
            expect(gate.shouldAcceptAudio(pts: tAudioEnd))
            gate.recordAppendedAudio(pts: tAudioEnd)

            expectEqual(CMTimeCompare(gate.finalEndPTS, tAudioEnd), 0)
            gate.recordAppendedAudio(pts: tAudioEnd, duration: CMTime(seconds: 0.1, preferredTimescale: 600))
            expectClose(CMTimeGetSeconds(gate.finalEndPTS), 11.6, accuracy: 0.001)
            expectClose(CMTimeGetSeconds(gate.finalEndPTS(elapsedSeconds: 5)), 15.0, accuracy: 0.001)
            expect(!ScreenRecordingController.shouldStopForDuration(format: .gif, elapsed: 59.999))
            expect(ScreenRecordingController.shouldStopForDuration(format: .gif, elapsed: 60))
            expect(!ScreenRecordingController.shouldStopForDuration(format: .mp4, elapsed: 86_400))
        }

        r.register(.unit, "RecordingStartError: pure preflight reports active-session and disk blockers") {
            let minimum = ScreenRecordingController.minimumRecordingFreeBytes
            expect(ScreenRecordingController.preflightIssue(isRecording: false, availableBytes: minimum) == nil,
                   "Enough disk space and no active session must allow recording")
            expectEqual(
                ScreenRecordingController.preflightIssue(isRecording: true, availableBytes: minimum),
                .alreadyRecording
            )
            expectEqual(
                ScreenRecordingController.preflightIssue(isRecording: false, availableBytes: minimum - 1),
                .insufficientDiskSpace(availableBytes: minimum - 1)
            )
            expect(ScreenRecordingController.preflightIssue(
                isRecording: false, availableBytes: nil, minimumBytes: minimum
            ) == nil, "Unavailable filesystem metadata must not fabricate a disk-full error")
        }

        r.register(.unit, "RecordingFrameProcessor & CaptureOverlayGeometry: preserves text & shape annotations during GIF/MP4 recording") {
            let sel = CGRect(x: 100, y: 80, width: 200, height: 140)
            let red = NSColor(srgbRed: 0.96, green: 0.26, blue: 0.21, alpha: 1.0)
            let items: [AnnotationItem] = [
                .rectangle(rect: CGRect(x: 120, y: 100, width: 100, height: 60), color: red, lineWidth: 4),
                .text(origin: CGPoint(x: 130, y: 120), text: "KEEP", color: red, fontSize: 22),
                .mosaic(points: [CGPoint(x: 150, y: 150)], brushWidth: 20, blockSize: 16),
                .solidMask(points: [CGPoint(x: 160, y: 150)], brushWidth: 20, color: red)
            ]

            let overlays = CaptureOverlayGeometry.buildRecordingOverlayAnnotations(from: items, selectionRect: sel)
            expectEqual(overlays.count, 2, "Must preserve non-mask annotations (rect + text) and exclude mosaic/solidMask")
            if case .rectangle(let r, _, _) = overlays[0] {
                expectEqual(r, CGRect(x: 20, y: 20, width: 100, height: 60), "Annotation must translate into selection-local coordinates")
            } else {
                expect(false, "First preserved annotation must be rectangle")
            }

            let w = 200, h = 140
            var frame = [UInt8](repeating: 255, count: w * h * 4)
            let opts = RecordingOptions(
                format: .gif,
                captureSystemAudio: false,
                maskRegions: [],
                overlayAnnotations: overlays,
                selectionSize: sel.size,
                watermarkConfig: .default,
                watermarkOverride: nil
            )
            let proc = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)
            expect(proc.needsProcessing, "Processor must activate when overlayAnnotations are present")
            proc.prepareWatermarkOverlay(pixelSize: CGSize(width: w, height: h))
            frame.withUnsafeMutableBufferPointer {
                proc.processInPlaceBGRA($0.baseAddress!, width: w, height: h, bytesPerRow: w * 4)
            }

            var redPixels = 0
            for idx in stride(from: 0, to: frame.count, by: 4) {
                let b = frame[idx], g = frame[idx + 1], rCh = frame[idx + 2]
                if rCh > 200 && g < 120 && b < 120 {
                    redPixels += 1
                }
            }
            expect(redPixels > 200, "Preserved rectangle & text annotations must render onto recorded BGRA frame (got \(redPixels) red pixels)")
        }
    }
}

private extension WatermarkConfig {
    mutating func enabledForMP4OrGIFTest(format: RecordingFormat) {
        if format == .gif { enabledForGIF = true } else { enabledForVideo = true }
    }
}
