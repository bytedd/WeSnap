import Cocoa
import CoreMedia
import CoreVideo
import ImageIO

enum GIFEncoderTests {
    @MainActor
    static func registerAll() {
        let r = TestRunner.shared

        r.register(.integration, "GIFRecordingEncoder: static dedup, 3 presets, ImageIO decode & compact < original") {
            let f1 = makeCanvas(width: 320, height: 240, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 80))
            }
            let f2 = makeCanvas(width: 320, height: 240, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 80))
                ctx.setFillColor(NSColor.systemOrange.cgColor)
                ctx.fill(CGRect(x: 160, y: 110, width: 80, height: 60))
            }
            let f3 = makeCanvas(width: 320, height: 240, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 80))
                ctx.setFillColor(NSColor.systemPurple.cgColor)
                ctx.fill(CGRect(x: 170, y: 120, width: 80, height: 60))
            }

            let enc = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: 10.0)
            defer { enc.clear() }
            enc.append(cgImage: f1)
            enc.append(cgImage: f1) // duplicate merged
            enc.append(cgImage: f2)
            enc.append(cgImage: f3)
            expectEqual(enc.frameCount, 3, "Consecutive identical frames must be deduplicated")

            try withTempDirectory { dir in
                let origURL = dir.appendingPathComponent("orig.gif")
                let balURL = dir.appendingPathComponent("bal.gif")
                let cmpURL = dir.appendingPathComponent("cmp.gif")

                expect(enc.writeGIF(to: origURL, preset: .original), "Original GIF export must succeed")
                expect(enc.writeGIF(to: balURL, preset: .balanced), "Balanced GIF export must succeed")
                expect(enc.writeGIF(to: cmpURL, preset: .compact), "Compact GIF export must succeed")

                let origData = try Data(contentsOf: origURL)
                let cmpData = try Data(contentsOf: cmpURL)
                expectEqual(String(bytes: origData.prefix(6), encoding: .ascii), "GIF89a")
                expectEqual(origData.last, 0x3B, "GIF must terminate with 0x3B trailer")
                expect(cmpData.count < origData.count, "Compact GIF (\(cmpData.count) B) must be smaller than Original (\(origData.count) B)")

                // Decode and verify all 3 presets via ImageIO
                let origSrc = try require(CGImageSourceCreateWithURL(origURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(origSrc), 3)
                let d0 = try require(CGImageSourceCreateImageAtIndex(origSrc, 0, nil))
                let d1 = try require(CGImageSourceCreateImageAtIndex(origSrc, 1, nil))
                expectEqual(d0.width, 320)
                expectEqual(d0.height, 240)
                expect(imagesDiffer(d0, d1), "Decoded dirty-rect frame 1 must differ from frame 0")

                let balSrc = try require(CGImageSourceCreateWithURL(balURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(balSrc), 3)
                let bd0 = try require(CGImageSourceCreateImageAtIndex(balSrc, 0, nil))
                expectEqual(bd0.width, 240)
                expectEqual(bd0.height, 180)

                let cmpSrc = try require(CGImageSourceCreateWithURL(cmpURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(cmpSrc), 2, "Compact stride=2 over 3 frames must emit 2 frames")
                let cd0 = try require(CGImageSourceCreateImageAtIndex(cmpSrc, 0, nil))
                expectEqual(cd0.width, 160)
                expectEqual(cd0.height, 120)
            }
        }

        r.register(.integration, "GIFRecordingEncoder: production CVPixelBuffer+PTS path, padded stride, alpha noise, maxFrames & processor") {
            let w = 100, h = 80
            // 200ms maxFrames test: fps=10, maxDuration=0.3 -> maxFrames=3
            let enc = GIFRecordingEncoder(fps: 10.0, maxDurationSeconds: 0.3)
            defer { enc.clear() }

            let solidBlueMask = RecordingMaskRegion(
                rectNormalized: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5),
                isSolid: true,
                solidBGRA: (250, 40, 20, 255)
            )
            let opts = RecordingOptions(format: .gif, captureSystemAudio: false, maskRegions: [solidBlueMask], watermarkConfig: .default, watermarkOverride: nil)
            let proc = RecordingFrameProcessor(options: opts, scaleFactor: 1.0)

            let pb1 = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (240, 240, 240, 255)))
            // pb1AlphaOnly differs ONLY in alpha byte -> RGB mask must treat it as identical & merge delay!
            let pb1AlphaOnly = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (240, 240, 240, 180)))
            let pb2 = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (240, 240, 240, 255)) { base, _, _, bpr in
                for y in 10..<30 {
                    let row = base + y * bpr
                    for x in 60..<90 {
                        let off = x * 4
                        row[off] = 10; row[off + 1] = 200; row[off + 2] = 10; row[off + 3] = 255
                    }
                }
            })
            let pbWrongSize = try require(makeCVPixelBuffer(width: 64, height: 64, fillBGRA: (0, 0, 0, 255)))
            let pb3 = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (40, 40, 220, 255)))
            let pb4Overflow = try require(makeCVPixelBuffer(width: w, height: h, bytesPerRowAlignment: 128, fillBGRA: (220, 40, 220, 255)))

            enc.append(pixelBuffer: pb1, pts: CMTime(seconds: 1.0, preferredTimescale: 600), processor: proc)
            enc.append(pixelBuffer: pb1AlphaOnly, pts: CMTime(seconds: 1.5, preferredTimescale: 600), processor: proc)
            expectEqual(enc.frameCount, 1, "Alpha-only differences must NOT emit spurious GIF frames")

            enc.append(pixelBuffer: pbWrongSize, pts: CMTime(seconds: 1.7, preferredTimescale: 600), processor: proc)
            expectEqual(enc.frameCount, 1, "Mismatched frame dimensions must be ignored safely")

            enc.append(pixelBuffer: pb2, pts: CMTime(seconds: 2.0, preferredTimescale: 600), processor: proc)
            enc.append(pixelBuffer: pb3, pts: CMTime(seconds: 2.5, preferredTimescale: 600), processor: proc)
            enc.append(pixelBuffer: pb4Overflow, pts: CMTime(seconds: 3.0, preferredTimescale: 600), processor: proc)
            expectEqual(enc.frameCount, 3, "maxFrames cap (3) must prevent unbounded frame accumulation")

            try withTempDirectory { dir in
                let outURL = dir.appendingPathComponent("cvpb.gif")
                expect(enc.writeGIF(to: outURL, preset: .original))
                let src = try require(CGImageSourceCreateWithURL(outURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(src), 3)
                let frame0 = try require(CGImageSourceCreateImageAtIndex(src, 0, nil))
                // Bottom-left quadrant (AppKit y=0..0.5 -> top-left y=40..80, x=0..50) must have blue mask applied
                expectPixelClose(frame0, x: 20, yTop: 60, r: 20, g: 40, b: 250, tolerance: 35, "Processor solid mask must be baked into CVPixelBuffer GIF frame")
            }
        }

        r.register(.integration, "GIFRecordingEncoder: previous frame owns PTS delay and final static hold") {
            let enc = GIFRecordingEncoder(fps: 10, maxDurationSeconds: 45)
            defer { enc.clear() }
            let a = try require(makeCVPixelBuffer(width: 32, height: 32, bytesPerRowAlignment: 128, fillBGRA: (255, 255, 255, 255)))
            let b = try require(makeCVPixelBuffer(width: 32, height: 32, bytesPerRowAlignment: 128, fillBGRA: (0, 0, 0, 255)))
            enc.append(pixelBuffer: a, pts: CMTime(seconds: 1, preferredTimescale: 600), processor: nil)
            enc.append(pixelBuffer: b, pts: CMTime(seconds: 6, preferredTimescale: 600), processor: nil)
            enc.finishTiming(elapsedSeconds: 7)
            try withTempDirectory { dir in
                let url = dir.appendingPathComponent("timing.gif")
                expect(enc.writeGIF(to: url, preset: .original))
                let src = try require(CGImageSourceCreateWithURL(url as CFURL, nil))
                expectEqual(CGImageSourceGetCount(src), 2)
                @MainActor
                func delay(_ index: Int) throws -> Double {
                    let props = try require(CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any])
                    let gif = try require(props[kCGImagePropertyGIFDictionary as String] as? [String: Any])
                    return try require((gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                        ?? (gif[kCGImagePropertyGIFDelayTime as String] as? Double))
                }
                expectClose(try delay(0), 5, accuracy: 0.02)
                expectClose(try delay(1), 2, accuracy: 0.02)
            }
        }

        r.register(.integration, "GIFRecordingEncoder: high-entropy LZW >4096 clearCode reset, odd-width diff, append-after-export & failure recovery") {
            // 1. High-entropy 160x120 = 19,200 pixels forces multiple >4096 LZW clearCode resets.
            // Place a known marker block in the bottom-right AFTER the high-entropy rows so any LZW
            // clear-code / bit-width desync corrupts the marker and fails pixel-fidelity verification.
            let hiW = 160, hiH = 120
            var hiBytes1 = makeHighEntropyBGRA(width: hiW, height: hiH, seed: 101)
            var hiBytes2 = makeHighEntropyBGRA(width: hiW, height: hiH, seed: 202)
            for y in (hiH - 16)..<hiH {
                for x in (hiW - 20)..<hiW {
                    let off = (y * hiW + x) * 4
                    // Frame 0 marker: pure red (BGRA = 0, 0, 255, 255)
                    hiBytes1[off] = 0; hiBytes1[off + 1] = 0; hiBytes1[off + 2] = 255; hiBytes1[off + 3] = 255
                    // Frame 1 marker: pure green (BGRA = 0, 255, 0, 255)
                    hiBytes2[off] = 0; hiBytes2[off + 1] = 255; hiBytes2[off + 2] = 0; hiBytes2[off + 3] = 255
                }
            }
            let hiImg1 = try require(makeCGImage(fromBGRA: hiBytes1, width: hiW, height: hiH))
            let hiImg2 = try require(makeCGImage(fromBGRA: hiBytes2, width: hiW, height: hiH))

            let hiEnc = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: 10.0)
            defer { hiEnc.clear() }
            hiEnc.append(cgImage: hiImg1)
            hiEnc.append(cgImage: hiImg2)
            expectEqual(hiEnc.frameCount, 2)

            try withTempDirectory { dir in
                let origHi = dir.appendingPathComponent("hi_orig.gif")
                let balHi = dir.appendingPathComponent("hi_bal.gif")
                expect(hiEnc.writeGIF(to: origHi, preset: .original))
                // Balanced re-encode exercises BOTH FastGIFLZW.decode and FastGIFLZW.encode across 4096 dictionary resets!
                expect(hiEnc.writeGIF(to: balHi, preset: .balanced))

                for url in [origHi, balHi] {
                    let src = try require(CGImageSourceCreateWithURL(url as CFURL, nil))
                    expectEqual(CGImageSourceGetCount(src), 2, "High-entropy LZW GIF at \(url.lastPathComponent) must decode both frames cleanly")
                    let f0 = try require(CGImageSourceCreateImageAtIndex(src, 0, nil))
                    let f1 = try require(CGImageSourceCreateImageAtIndex(src, 1, nil))
                    expect(imagesDiffer(f0, f1), "High-entropy decoded frames must remain distinct")
                    // Post-LZW-reset bottom-right marker MUST decode to exact red (frame 0) and green (frame 1)!
                    expectPixelClose(f0, x: f0.width - 6, yTop: f0.height - 6, r: 255, g: 0, b: 0, tolerance: 25, "Frame 0 post-4096-reset marker must stay red in \(url.lastPathComponent)")
                    expectPixelClose(f1, x: f1.width - 6, yTop: f1.height - 6, r: 0, g: 255, b: 0, tolerance: 25, "Frame 1 post-4096-reset marker must stay green in \(url.lastPathComponent)")
                }
            }

            // 2. Odd-width (101x77) bottom-right diff + append-after-export (trailer rewind) + failed export cleanup.
            let ow = 101, oh = 77
            let oddA = makeCanvas(width: ow, height: oh, fill: .white)
            let oddB = makeCanvas(width: ow, height: oh, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemRed.cgColor)
                ctx.fill(CGRect(x: ow - 5, y: 0, width: 5, height: 5))
            }
            let oddC = makeCanvas(width: ow, height: oh, fill: .white) { ctx in
                ctx.setFillColor(NSColor.systemGreen.cgColor)
                ctx.fill(CGRect(x: 0, y: oh - 5, width: 5, height: 5))
            }
            let oddEnc = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: 10.0)
            defer { oddEnc.clear() }
            oddEnc.append(cgImage: oddA)
            oddEnc.append(cgImage: oddB)
            expectEqual(oddEnc.frameCount, 2, "Odd-width bottom-right pixel change must be detected")

            try withTempDirectory { dir in
                let firstURL = dir.appendingPathComponent("odd_first.gif")
                expect(oddEnc.writeGIF(to: firstURL, preset: .original))

                // Append another frame AFTER an export (exercises 0x3B trailer rewind path!)
                oddEnc.append(cgImage: oddC)
                expectEqual(oddEnc.frameCount, 3)

                let secondURL = dir.appendingPathComponent("odd_second.gif")
                expect(oddEnc.writeGIF(to: secondURL, preset: .original))
                let src2 = try require(CGImageSourceCreateWithURL(secondURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(src2), 3, "Appending frame after prior export must rewind trailer cleanly and decode 3 frames")

                // Failed export to nonexistent parent directory must return false, set lastErrorMessage, and preserve stream for retry.
                let badURL = dir.appendingPathComponent("nonexistent_subdir/out.gif")
                expect(!oddEnc.writeGIF(to: badURL, preset: .balanced), "Export to missing directory must fail cleanly")
                expect(oddEnc.lastErrorMessage != nil, "Failed export must populate lastErrorMessage")

                let retryURL = dir.appendingPathComponent("odd_retry.gif")
                expect(oddEnc.writeGIF(to: retryURL, preset: .balanced), "Retry export after failure must still succeed")
                let retrySrc = try require(CGImageSourceCreateWithURL(retryURL as CFURL, nil))
                expectEqual(CGImageSourceGetCount(retrySrc), 3)

                // Verify zero leftover staging files in dir.
                let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".WeSnap_gif_stage_") }
                expectEqual(leftovers.count, 0, "No .WeSnap_gif_stage_* temp files may remain after export")
            }
        }

        r.register(.integration, "GIFRecordingEncoder: cumulative delay quantization does not drift at 12fps") {
            let enc = GIFRecordingEncoder(fps: 12.0, maxDurationSeconds: 10.0)
            defer { enc.clear() }
            let white = try require(makeCVPixelBuffer(width: 16, height: 16, fillBGRA: (255, 255, 255, 255)))
            let black = try require(makeCVPixelBuffer(width: 16, height: 16, fillBGRA: (0, 0, 0, 255)))
            for i in 0..<120 {
                enc.append(pixelBuffer: i % 2 == 0 ? white : black, processor: nil)
            }
            expectEqual(enc.frameCount, 120)
            enc.finishTiming(elapsedSeconds: 10.0)

            try withTempDirectory { dir in
                let url = dir.appendingPathComponent("timing_12fps.gif")
                expect(enc.writeGIF(to: url, preset: .original))
                let src = try require(CGImageSourceCreateWithURL(url as CFURL, nil))
                var total = 0.0
                for index in 0..<CGImageSourceGetCount(src) {
                    let props = try require(CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any])
                    let gif = try require(props[kCGImagePropertyGIFDictionary as String] as? [String: Any])
                    let delay = try require((gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                        ?? (gif[kCGImagePropertyGIFDelayTime as String] as? Double))
                    total += delay
                }
                expectClose(total, 10.0, accuracy: 0.011,
                            "120 frames at 12fps must quantize to ~10s instead of 9.6s (got \(total))")
            }
        }

        r.register(.integration, "GIFRecordingEncoder: finishTiming enforces hard duration cap and keeps valid prefix") {
            let enc = GIFRecordingEncoder(fps: 10.0, maxDurationSeconds: 0.25)
            defer { enc.clear() }
            let white = try require(makeCVPixelBuffer(width: 24, height: 24, fillBGRA: (255, 255, 255, 255)))
            let black = try require(makeCVPixelBuffer(width: 24, height: 24, fillBGRA: (0, 0, 0, 255)))
            enc.append(pixelBuffer: white, processor: nil)
            enc.append(pixelBuffer: black, processor: nil)
            enc.append(pixelBuffer: white, processor: nil)
            enc.finishTiming(elapsedSeconds: 5.0)

            try withTempDirectory { dir in
                let url = dir.appendingPathComponent("hard_cap.gif")
                expect(enc.writeGIF(to: url, preset: .original))
                let src = try require(CGImageSourceCreateWithURL(url as CFURL, nil))
                expect(CGImageSourceGetCount(src) <= 3)
                var total = 0.0
                for index in 0..<CGImageSourceGetCount(src) {
                    let props = try require(CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any])
                    let gif = try require(props[kCGImagePropertyGIFDictionary as String] as? [String: Any])
                    let delay = try require((gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                        ?? (gif[kCGImagePropertyGIFDelayTime as String] as? Double))
                    total += delay
                }
                expect(total <= 0.251, "GIF duration must never exceed the configured hard cap (got \(total))")
                expectClose(total, 0.25, accuracy: 0.011, "Trimmed prefix should use the full allowed duration")
            }
        }

        r.register(.integration, "GIFRecordingEncoder: trimming tail frames removes their bytes from original export") {
            let enc = GIFRecordingEncoder(fps: 10.0, maxDurationSeconds: 0.25)
            defer { enc.clear() }
            let white = try require(makeCVPixelBuffer(width: 24, height: 24, fillBGRA: (255, 255, 255, 255)))
            let black = try require(makeCVPixelBuffer(width: 24, height: 24, fillBGRA: (0, 0, 0, 255)))
            // Large PTS gaps make the encoded timeline far exceed the cap, forcing
            // removeLastFrameFromStream rather than merely shortening the final delay.
            enc.append(pixelBuffer: white, pts: CMTime(seconds: 0, preferredTimescale: 600), processor: nil)
            enc.append(pixelBuffer: black, pts: CMTime(seconds: 1, preferredTimescale: 600), processor: nil)
            enc.append(pixelBuffer: white, pts: CMTime(seconds: 2, preferredTimescale: 600), processor: nil)
            enc.finishTiming(elapsedSeconds: 2.1)

            try withTempDirectory { dir in
                let url = dir.appendingPathComponent("hard_cap_tail.gif")
                expect(enc.writeGIF(to: url, preset: .original))
                let src = try require(CGImageSourceCreateWithURL(url as CFURL, nil))
                expectEqual(CGImageSourceGetCount(src), enc.frameCount,
                            "Original export frame count must match trimmed metadata (no orphan tail frame)")
                var total = 0.0
                for index in 0..<CGImageSourceGetCount(src) {
                    let props = try require(CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any])
                    let gif = try require(props[kCGImagePropertyGIFDictionary as String] as? [String: Any])
                    let delay = try require((gif[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                        ?? (gif[kCGImagePropertyGIFDelayTime as String] as? Double))
                    total += delay
                }
                expect(total <= 0.251, "Original export must honor the hard cap after tail-frame trimming (got \(total))")
            }
        }
    }
}
